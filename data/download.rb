#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "net/http"
require "uri"
require "zlib"

ROOT = File.expand_path("..", __dir__)
SOURCE_PATH = File.join(ROOT, "data", "source.json")
ARCHIVE_PATH = File.join(ROOT, "data", "emails.jsonl.gz")
OUTPUT_PATH = File.join(ROOT, "data", "emails", "emails.jsonl")
FORCE = ARGV.include?("--force")

def fetch(uri, redirects = 5)
  raise "Too many redirects while downloading the email archive" if redirects.negative?

  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = uri.scheme == "https"
  http.open_timeout = 30
  http.read_timeout = 120
  response = http.get(uri.request_uri)
  case response
  when Net::HTTPSuccess
    response.body
  when Net::HTTPRedirection
    fetch(URI.join(uri.to_s, response["location"]), redirects - 1)
  else
    raise "Could not download #{uri}: #{response.code} #{response.message}"
  end
end

def unpack
  FileUtils.mkdir_p(File.dirname(OUTPUT_PATH))
  tmp = "#{OUTPUT_PATH}.#{Process.pid}.tmp"
  count = 0
  Zlib::GzipReader.open(ARCHIVE_PATH) do |gzip|
    File.open(tmp, "w", encoding: "UTF-8") do |out|
      gzip.each_line do |line|
        out.write(line)
        count += 1 unless line.strip.empty?
      end
    end
  end
  File.rename(tmp, OUTPUT_PATH)
  count
ensure
  FileUtils.rm_f(tmp) if defined?(tmp) && File.exist?(tmp)
end

source = JSON.parse(File.read(SOURCE_PATH, encoding: "UTF-8"))
FileUtils.mkdir_p(File.dirname(ARCHIVE_PATH))

if FORCE || !File.file?(ARCHIVE_PATH)
  puts "Downloading #{source['url']} ..."
  body = fetch(URI(source["url"]))
  File.binwrite(ARCHIVE_PATH, body)
end

expected = source["sha256"].to_s
actual = Digest::SHA256.file(ARCHIVE_PATH).hexdigest
if !expected.empty? && actual != expected
  raise "Checksum mismatch for #{ARCHIVE_PATH}: expected #{expected}, got #{actual}"
end

if File.file?(OUTPUT_PATH) && !FORCE
  puts "#{OUTPUT_PATH} already exists. Pass --force to rebuild it."
else
  count = unpack
  expected_count = source["emails"]
  if expected_count && count != expected_count
    raise "Unpacked #{count} emails, but source.json says #{expected_count}"
  end
  puts "Wrote #{count} emails to #{OUTPUT_PATH}."
end
