#!/usr/bin/env ruby
# Signs CI builds with a throwaway distribution cert + profile so Xcode account login is never needed.
# Based on Log66's asc_signing.rb; Vanta needs no extra capabilities.
require "openssl"
require "base64"
require "json"
require "net/http"
require "securerandom"
require "fileutils"
require "tmpdir"

API = "https://api.appstoreconnect.apple.com".freeze

def b64url(data)
  Base64.urlsafe_encode64(data, padding: false)
end

def jwt
  key = OpenSSL::PKey.read(File.read(ENV.fetch("ASC_KEY_PATH")))
  now = Time.now.to_i
  header = { alg: "ES256", kid: ENV.fetch("ASC_KEY_ID"), typ: "JWT" }
  payload = { iss: ENV.fetch("ASC_ISSUER_ID"), iat: now, exp: now + 600, aud: "appstoreconnect-v1" }
  input = "#{b64url(header.to_json)}.#{b64url(payload.to_json)}"
  der = key.sign(OpenSSL::Digest::SHA256.new, input)
  raw = OpenSSL::ASN1.decode(der).value.map { |v| v.value.to_s(2).rjust(32, "\x00".b) }.join
  "#{input}.#{b64url(raw)}"
end

def request(method, path, body = nil)
  uri = URI("#{API}#{path}")
  klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method)
  req = klass.new(uri, "Authorization" => "Bearer #{jwt}", "Content-Type" => "application/json")
  req.body = body.to_json if body
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
  [res.code.to_i, parse_json(res.body.to_s)]
end

def parse_json(text)
  return {} if text.empty?

  JSON.parse(text)
rescue JSON::ParserError
  { "raw" => text }
end

def api_errors(json)
  Array(json["errors"]).map { |e| e["detail"] || e["title"] }.compact.join("; ")
end

def fail!(message)
  puts "::error::#{message}"
  exit 1
end

def check!(code, json, action)
  return if code.between?(200, 299)

  case code
  when 401
    fail!("App Store Connect rejected the API key (401) while trying to #{action}. Check the key ID, issuer ID and .p8 contents.")
  when 403
    fail!("The API key is not allowed to #{action} (403). Use a Team key with the Admin role (App Store Connect > Users and Access > Integrations).")
  else
    fail!("Could not #{action} (HTTP #{code}): #{api_errors(json)}")
  end
end

def write_env(pairs)
  File.open(ENV.fetch("GITHUB_ENV"), "a") { |f| pairs.each { |k, v| f.puts("#{k}=#{v}") } }
end

def enc(value)
  URI.encode_www_form_component(value)
end

# Registers the App ID in our team if it is not there yet. Bundle IDs are global across Apple,
# so a 409 here means another team already owns the identifier.
def ensure_bundle_id(identifier)
  code, json = request(:get, "/v1/bundleIds?filter%5Bidentifier%5D=#{enc(identifier)}&limit=200")
  check!(code, json, "read bundle IDs")
  match = Array(json["data"]).find { |d| d.dig("attributes", "identifier") == identifier }
  if match
    puts "Bundle ID #{identifier} is already registered in this team."
    return match
  end

  code, json = request(:post, "/v1/bundleIds", {
    data: { type: "bundleIds", attributes: { identifier: identifier, name: ENV.fetch("APP_NAME"), platform: "IOS" } }
  })
  if code == 409
    fail!("Bundle ID #{identifier} is not available (probably owned by another Apple team): #{api_errors(json)}. Pick a new identifier in project.yml and the workflow BUNDLE_ID.")
  end
  check!(code, json, "register bundle ID #{identifier}")
  puts "Registered bundle ID #{identifier}."
  json.fetch("data")
end

def check_app_record(identifier)
  code, json = request(:get, "/v1/apps?filter%5BbundleId%5D=#{enc(identifier)}&limit=10")
  check!(code, json, "read App Store Connect apps")
  app = Array(json["data"]).find { |d| d.dig("attributes", "bundleId") == identifier }
  if app
    puts "App Store Connect app record found (Apple ID #{app['id']}, name #{app.dig('attributes', 'name')})."
    write_env("HAS_APP_RECORD" => "1")
  else
    puts "::warning::No App Store Connect app record for #{identifier} yet. Archive/export will still run; upload will be skipped."
    write_env("HAS_APP_RECORD" => "0")
  end
end

def create_certificate(key)
  csr = OpenSSL::X509::Request.new
  csr.version = 0
  csr.subject = OpenSSL::X509::Name.parse("/CN=Vanta CI")
  csr.public_key = key
  csr.sign(key, OpenSSL::Digest::SHA256.new)

  code, json = request(:post, "/v1/certificates", {
    data: { type: "certificates", attributes: { certificateType: "DISTRIBUTION", csrContent: csr.to_pem } }
  })
  if code == 409
    fail!("Apple would not create another distribution certificate: #{api_errors(json)}. Revoke unused Apple Distribution certificates at developer.apple.com > Certificates, then re-run.")
  end
  check!(code, json, "create a distribution certificate")

  cert_id = json.dig("data", "id")
  write_env("ASC_CERT_ID" => cert_id)
  [cert_id, OpenSSL::X509::Certificate.new(Base64.decode64(json.dig("data", "attributes", "certificateContent")))]
end

def create_profile(bundle_resource_id, cert_id, name)
  code, json = request(:post, "/v1/profiles", {
    data: {
      type: "profiles",
      attributes: { name: name, profileType: "IOS_APP_STORE" },
      relationships: {
        bundleId: { data: { type: "bundleIds", id: bundle_resource_id } },
        certificates: { data: [{ type: "certificates", id: cert_id }] }
      }
    }
  })
  check!(code, json, "create an App Store provisioning profile")
  write_env("ASC_PROFILE_ID" => json.dig("data", "id"))
  attrs = json.dig("data", "attributes")
  [attrs.fetch("uuid"), Base64.decode64(attrs.fetch("profileContent"))]
end

def install_profile(uuid, content)
  [
    File.join(Dir.home, "Library/MobileDevice/Provisioning Profiles"),
    File.join(Dir.home, "Library/Developer/Xcode/UserData/Provisioning Profiles")
  ].each do |dir|
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "#{uuid}.mobileprovision"), content)
  end
end

def setup
  bundle_id = ENV.fetch("BUNDLE_ID")
  bundle = ensure_bundle_id(bundle_id)
  check_app_record(bundle_id)

  key = OpenSSL::PKey::RSA.new(2048)
  cert_id, cert = create_certificate(key)
  team_id = cert.subject.to_a.find { |entry| entry[0] == "OU" }&.at(1)
  fail!("Could not read the Team ID from the new certificate.") unless team_id
  puts "Apple Team ID: #{team_id}" # not a secret; printed so it can be recorded

  profile_name = "Vanta CI #{ENV.fetch('GITHUB_RUN_ID', Time.now.to_i)}-#{ENV.fetch('GITHUB_RUN_ATTEMPT', '1')}"
  uuid, content = create_profile(bundle.fetch("id"), cert_id, profile_name)
  install_profile(uuid, content)

  p12_password = SecureRandom.hex(16)
  p12_path = File.join(ENV.fetch("RUNNER_TEMP", Dir.tmpdir), "signing.p12")
  p12 = OpenSSL::PKCS12.create(p12_password, "Vanta CI", key, cert, nil, "PBE-SHA1-3DES", "PBE-SHA1-3DES")
  File.binwrite(p12_path, p12.to_der)

  puts "::add-mask::#{p12_password}"
  write_env(
    "APPLE_TEAM_ID" => team_id,
    "PROFILE_NAME" => profile_name,
    "PROFILE_UUID" => uuid,
    "SIGNING_P12_PATH" => p12_path,
    "SIGNING_P12_PASSWORD" => p12_password
  )
  puts "Created distribution certificate and profile '#{profile_name}' for #{bundle_id}."
end

def cleanup
  { "ASC_PROFILE_ID" => "/v1/profiles/", "ASC_CERT_ID" => "/v1/certificates/" }.each do |env, prefix|
    id = ENV[env].to_s
    next if id.empty?

    code, json = request(:delete, "#{prefix}#{id}")
    puts code.between?(200, 299) ? "Removed #{prefix}#{id}" : "::warning::Could not remove #{prefix}#{id} (HTTP #{code}): #{api_errors(json)}"
  end
rescue StandardError => e
  puts "::warning::Cleanup failed: #{e.message}"
end

case ARGV[0]
when "setup" then setup
when "cleanup" then cleanup
else
  fail!("Usage: asc_signing.rb setup|cleanup")
end
