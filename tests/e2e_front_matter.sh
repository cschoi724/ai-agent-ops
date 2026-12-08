#!/usr/bin/env sh
# The shared front matter reader accepts CRLF files and spaces after the
# opening marker, and history records written that way keep their metadata.
set -eu

repo_root="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"

ruby -I "$repo_root/runtime" -r front_matter -r history -e '
  def check(ok, message)
    abort("FAIL: #{message}") unless ok
  end

  data, body = FrontMatter.split("---  \r\nschema: aiops.history.v1\r\ntitle: CRLF\r\n---\r\nbody\r\n", "crlf")
  check(data == { "schema" => "aiops.history.v1", "title" => "CRLF" }, "CRLF front matter should parse")
  check(body == "body\n", "CRLF body should come back with LF")
  check(FrontMatter.data("no front matter\n").nil?, "a file without front matter has no data")
  check(FrontMatter.problem("---\r\na: [\r\n---\r\n").to_s.include?("not valid"), "broken YAML should be explained")

  record = History.parse_front_matter("---\r\nschema: aiops.history.v1\r\ncategory: cleanup\r\n---\r\n\r\n# Title\r\n")
  check(record.is_a?(Hash) && record["schema"] == "aiops.history.v1", "a CRLF history record should keep its front matter")
'

printf '%s\n' "ok: front matter"
