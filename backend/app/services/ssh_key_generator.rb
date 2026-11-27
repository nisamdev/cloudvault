# frozen_string_literal: true

require "etc"
require "open3"
require "tmpdir"

# A keypair made with the real ssh-keygen, not a hand-rolled encoder.
#
# The OpenSSH private key format (bcrypt-kdf framing, padding, the lot) has
# plenty of room to get subtly wrong in a way that only shows up when the
# target server rejects it — which is exactly the moment this tool is meant
# to prevent. Shelling out to the binary that Coolify's own end will be
# reading the key with is the one way to be sure the two agree.
class SshKeyGenerator
  class Error < StandardError; end

  TYPES = %w[ed25519 rsa].freeze
  RSA_BITS = 4096

  def initialize(type:, comment: "")
    @type = TYPES.include?(type) ? type : "ed25519"
    @comment = comment.presence || "cloudvault"
  end

  def call
    Dir.mktmpdir("sshkeygen") do |dir|
      path = File.join(dir, "key")
      env = nss_wrapper_env(dir)
      run_keygen(env, path)

      {
        type: @type,
        private_key: File.read(path),
        public_key: File.read("#{path}.pub").strip,
        fingerprint: fingerprint(env, path)
      }
    end
  end

  private

  def run_keygen(env, path)
    args = [ "ssh-keygen", "-t", @type, "-f", path, "-N", "", "-C", @comment, "-q" ]
    args += [ "-b", RSA_BITS.to_s ] if @type == "rsa"

    _out, err, status = Open3.capture3(env, *args)
    raise Error, "Couldn't generate a key right now." unless status.success?

    raise Error, "ssh-keygen produced nothing." unless File.exist?(path) && File.exist?("#{path}.pub")
  rescue Errno::ENOENT
    # ssh-keygen itself is missing from the image — a deploy problem, not a
    # user one, but still nothing to show a stack trace for.
    Rails.logger.error("[ssh_keygen] ssh-keygen binary not found")
    raise Error, "This tool isn't available on this server."
  end

  def fingerprint(env, path)
    out, _err, status = Open3.capture3(env, "ssh-keygen", "-lf", "#{path}.pub")
    return nil unless status.success?

    # "2048 SHA256:abc... comment (RSA)" — just the hash, not the whole line.
    out.split(" ")[1]
  end

  # ssh-keygen calls getpwuid() on its own uid before it does anything else,
  # and refuses outright if that comes back empty — which it does for whatever
  # uid dev compose happens to run this container as (mapped to the host user,
  # to keep bind-mounted files editable, with no matching /etc/passwd entry).
  # Rather than fight that container setup, hand ssh-keygen a fake passwd/group
  # database of its own, readable only by this process, that answers for
  # exactly the uid it's about to ask after.
  def nss_wrapper_env(dir)
    return {} if known_uid?

    libnss_wrapper = find_libnss_wrapper
    return {} if libnss_wrapper.nil?

    passwd_file = File.join(dir, "passwd")
    group_file = File.join(dir, "group")
    File.write(passwd_file, "cloudvault:x:#{Process.uid}:#{Process.gid}:CloudVault:#{dir}:/bin/false\n")
    File.write(group_file, "cloudvault:x:#{Process.gid}:\n")

    {
      "LD_PRELOAD" => libnss_wrapper,
      "NSS_WRAPPER_PASSWD" => passwd_file,
      "NSS_WRAPPER_GROUP" => group_file
    }
  end

  def known_uid?
    Etc.getpwuid(Process.uid)
    true
  rescue ArgumentError
    false
  end

  def find_libnss_wrapper
    out, _err, status = Open3.capture3("ldconfig", "-p")
    return nil unless status.success?

    line = out.lines.find { |l| l.include?("libnss_wrapper.so") }
    line&.split("=>")&.last&.strip
  rescue Errno::ENOENT
    nil
  end
end
