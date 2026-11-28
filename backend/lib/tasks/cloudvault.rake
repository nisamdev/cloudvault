# frozen_string_literal: true

namespace :cloudvault do
  desc "Create the object storage bucket if it does not exist (MinIO in dev; no-op on R2/S3 when it already exists)"
  task ensure_bucket: :environment do
    require "aws-sdk-s3"

    bucket_name = ENV.fetch("S3_BUCKET", "cloudvault")

    client = Aws::S3::Client.new(
      access_key_id: ENV.fetch("S3_ACCESS_KEY_ID"),
      secret_access_key: ENV.fetch("S3_SECRET_ACCESS_KEY"),
      region: ENV.fetch("S3_REGION", "us-east-1"),
      endpoint: ENV.fetch("S3_ENDPOINT"),
      force_path_style: ENV.fetch("S3_FORCE_PATH_STYLE", "true") == "true"
    )

    begin
      client.head_bucket(bucket: bucket_name)
      puts "[cloudvault] bucket '#{bucket_name}' already exists"
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchBucket
      client.create_bucket(bucket: bucket_name)
      puts "[cloudvault] created bucket '#{bucket_name}'"
    rescue Aws::S3::Errors::Forbidden
      # Managed buckets (R2/S3 in production) are provisioned out of band and
      # the app's credentials usually cannot inspect or create them.
      puts "[cloudvault] no permission to inspect '#{bucket_name}'; assuming it exists"
    end
  end

  desc "Recalculate storage_used for every user and family from the files that actually exist"
  task recalculate_storage: :environment do
    # Counters are maintained incrementally on upload and delete, so a bug or an
    # interrupted transaction can leave them drifted. This recomputes them from
    # the records themselves. Safe to run at any time.
    User.find_each do |user|
      files = StoredFile.where(user_id: user.id)
      versions = FileVersion.joins(:stored_file).where(stored_files: { user_id: user.id })
      actual = files.sum(:size) + versions.sum(:size)

      next if user.storage_used == actual

      puts "user #{user.email}: #{user.storage_used} -> #{actual}"
      user.update_column(:storage_used, actual)
    end

    Family.find_each do |family|
      files = StoredFile.where(family_id: family.id)
      versions = FileVersion.joins(:stored_file).where(stored_files: { family_id: family.id })
      actual = files.sum(:size) + versions.sum(:size)

      next if family.family_storage_used == actual

      puts "family #{family.name}: #{family.family_storage_used} -> #{actual}"
      family.update_column(:family_storage_used, actual)
    end

    puts "storage recalculated"
  end

  desc "Backfill EXIF (capture date, GPS, camera) for images uploaded before extraction existed"
  task backfill_exif: :environment do
    scope = StoredFile.images.where(taken_at: nil)
    puts "[cloudvault] checking #{scope.count} images..."

    found = 0
    scope.find_each do |file|
      next unless file.attachment.attached?

      data = file.attachment.blob.open do |io|
        ExifExtractor.call(io, content_type: file.mime_type).to_h
      end

      next if data.empty?

      file.update_columns(data)
      found += 1
      puts "  #{file.name}: #{data.keys.join(", ")}"
    rescue StandardError => e
      puts "  #{file.name}: skipped (#{e.class})"
    end

    puts "[cloudvault] EXIF found for #{found} image(s)"
  end

  desc "Enqueue ProcessImageJob for pictures that still have no gallery thumbnail"
  task backfill_thumbnails: :environment do
    queued = 0

    StoredFile.active.find_each do |file|
      next unless file.picture?
      next if file.encrypted?
      next unless file.attachment.attached?
      next if file.thumbnail.attached?

      ProcessImageJob.perform_later(file.id)
      queued += 1
    end

    puts "[cloudvault] queued #{queued} thumbnail job(s)"
  end

  desc "List every account: family, role, storage used/quota, last sign-in"
  task accounts: :environment do
    human = ->(bytes) { ActiveSupport::NumberHelper.number_to_human_size(bytes.to_i) }
    pct = ->(used, quota) { quota.to_i.zero? ? "—" : "#{((used.to_f / quota) * 100).round(1)}%" }

    headers = %w[ID Email Name Family Role Used Quota Pct LastSignIn Created]
    rows = User.order(:id).map do |user|
      membership = user.current_membership

      [
        user.id.to_s,
        user.email,
        user.full_name.presence || "—",
        membership&.family&.name || "—",
        membership&.role || "—",
        human.call(user.storage_used),
        human.call(user.storage_quota),
        pct.call(user.storage_used, user.storage_quota),
        user.last_signed_in_at&.strftime("%Y-%m-%d") || "never",
        user.created_at.strftime("%Y-%m-%d")
      ]
    end

    widths = headers.each_with_index.map { |h, i| ([ h.size ] + rows.map { |r| r[i].size }).max }
    print_row = ->(cells) { puts cells.each_with_index.map { |c, i| c.ljust(widths[i]) }.join("  ") }

    print_row.call(headers)
    print_row.call(widths.map { |w| "-" * w })
    rows.each { |r| print_row.call(r) }

    puts "\n#{rows.size} accounts, #{human.call(User.sum(:storage_used))} total"

    puts "\n-- families --"
    family_headers = %w[ID Name Owner Members Used Quota Pct]
    family_rows = Family.order(:id).map do |family|
      [
        family.id.to_s,
        family.name,
        family.owner&.email || "—",
        family.family_members.count.to_s,
        human.call(family.family_storage_used),
        human.call(family.family_storage_quota),
        pct.call(family.family_storage_used, family.family_storage_quota)
      ]
    end
    family_widths = family_headers.each_with_index.map { |h, i| ([ h.size ] + family_rows.map { |r| r[i].size }).max }
    print_family_row = ->(cells) { puts cells.each_with_index.map { |c, i| c.ljust(family_widths[i]) }.join("  ") }

    print_family_row.call(family_headers)
    print_family_row.call(family_widths.map { |w| "-" * w })
    family_rows.each { |r| print_family_row.call(r) }
  end

  desc "Re-detect file types for uploads misfiled because the browser sent a vague Content-Type"
  task reclassify_files: :environment do
    require "marcel"

    fixed = 0

    StoredFile.where(file_type: "file").find_each do |file|
      next unless file.attachment.attached?

      # Marcel only needs the head of the file to match magic bytes.
      head = file.attachment.blob.open { |io| io.read(8192) }
      detected = Marcel::MimeType.for(StringIO.new(head.to_s), name: file.name)
      next if detected.blank? || detected == file.mime_type

      new_type = StoredFile.file_type_for(detected)
      next if new_type == file.file_type

      file.update_columns(mime_type: detected, file_type: new_type)
      ProcessImageJob.perform_later(file.id) if new_type == "image"

      fixed += 1
      puts "  #{file.name}: #{file.mime_type_previously_was rescue "file"} -> #{detected} (#{new_type})"
    rescue StandardError => e
      puts "  #{file.name}: skipped (#{e.class})"
    end

    puts "[cloudvault] reclassified #{fixed} file(s)"
  end
end
