# frozen_string_literal: true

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
      run_keygen(path)

      {
        type: @type,
        private_key: File.read(path),
        public_key: File.read("#{path}.pub").strip,
        fingerprint: fingerprint(path)
      }
    end
  end

  private

  def run_keygen(path)
    args = [ "ssh-keygen", "-t", @type, "-f", path, "-N", "", "-C", @comment, "-q" ]
    args += [ "-b", RSA_BITS.to_s ] if @type == "rsa"

    _out, err, status = Open3.capture3(*args)
    raise Error, "Couldn't generate a key right now." unless status.success?

    raise Error, "ssh-keygen produced nothing." unless File.exist?(path) && File.exist?("#{path}.pub")
  rescue Errno::ENOENT
    # ssh-keygen itself is missing from the image — a deploy problem, not a
    # user one, but still nothing to show a stack trace for.
    Rails.logger.error("[ssh_keygen] ssh-keygen binary not found")
    raise Error, "This tool isn't available on this server."
  end

  def fingerprint(path)
    out, _err, status = Open3.capture3("ssh-keygen", "-lf", "#{path}.pub")
    return nil unless status.success?

    # "2048 SHA256:abc... comment (RSA)" — just the hash, not the whole line.
    out.split(" ")[1]
  end
end
