#!/bin/sh
# Lint every Scoop manifest in a bucket directory (default: bucket/). A manifest must be a valid JSON object
# with semver version, description, https:// homepage, license, https:// url(s) and 64-char lowercase hex
# sha256 hash(es) (top-level or under every architecture entry), non-empty safe .exe bin entry, and safe
# relative paths in bin/extract_dir/extract_to. Each failure names the file and every reason.
set -u
dir=${1:-bucket}
command -v jq >/dev/null || { echo "FAIL: jq is not installed on this host"; exit 1; }
echo "lint-manifests: $(jq --version), $dir/"
fail=0
found=0
for f in "$dir"/*.json; do
  [ -e "$f" ] || continue
  found=$((found + 1))
  if ! jq empty "$f" >/dev/null 2>&1; then
    echo "FAIL: $f: not valid JSON: $(jq empty "$f" 2>&1 | head -n 1)"
    fail=1
    continue
  fi
  if ! problems=$(jq -r '
    def is_nonempty_str: (type == "string") and test("\\S");
    def is_semver:
      (type == "string") and test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?\\z");
    def is_https_url:
      (type == "string") and test("\\Ahttps://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?([/?#][^[:space:]]*)?\\z");
    def is_sha256:
      (type == "string") and test("\\A[0-9a-f]{64}\\z");
    def bad_rel_path($seg_re):
      (type != "string")
      or (. == "")
      or test("\\A[\\\\/]")
      or test("[\\\\/]\\z")
      or contains(":")
      or test("[\\x00-\\x1f\\x7f]")
      or (split("/") | map(split("\\")) | flatten | any(. == "" or . == "." or . == ".." or (test($seg_re) | not)));
    def bad_strict_rel_path: bad_rel_path("\\A[A-Za-z0-9._-]+\\z");
    def bad_template_rel_path: bad_rel_path("\\A[A-Za-z0-9._$-]+\\z");
    def disallowed_bin_names:
      ["cmd.exe", "powershell.exe", "pwsh.exe", "wscript.exe", "cscript.exe", "mshta.exe", "rundll32.exe", "regsvr32.exe", "certutil.exe", "msiexec.exe", "bash.exe", "sh.exe", "wsl.exe"];
    def check_url($val; $where):
      if ($val | type) == "string" then
        if ($val | is_https_url) then empty
        else "url\($where) must be an https:// URL: \($val)" end
      elif ($val | type) == "array" then
        if ($val | length) == 0 then "url\($where) must not be empty"
        else
          $val[] | if is_https_url then empty else "url\($where) must be an https:// URL: \(.)" end
        end
      else
        "url\($where) must be an https:// URL string or array"
      end;
    def check_hash($val; $where):
      if ($val | type) == "string" then
        if ($val | is_sha256) then empty
        else "hash\($where) must be a 64-char lowercase hex sha256: \($val)" end
      elif ($val | type) == "array" then
        if ($val | length) == 0 then "hash\($where) must not be empty"
        else
          $val[] | if is_sha256 then empty else "hash\($where) must be a 64-char lowercase hex sha256: \(.)" end
        end
      else
        "hash\($where) must be a 64-char lowercase hex sha256 string or array"
      end;
    def check_url_hash_pair($o; $where):
      (if ($o | has("url")) and ($o.url != null) and ($o.url != "") then check_url($o.url; $where) else "missing url\($where)" end),
      (if ($o | has("hash")) and ($o.hash != null) and ($o.hash != "") then check_hash($o.hash; $where) else "missing hash\($where)" end),
      (if ($o | has("url")) and ($o | has("hash"))
          and ((($o.url | type) == "string") or (($o.url | type) == "array"))
          and ((($o.hash | type) == "string") or (($o.hash | type) == "array")) then
        (if ($o.url | type) == "array" then ($o.url | length) else 1 end) as $uc |
        (if ($o.hash | type) == "array" then ($o.hash | length) else 1 end) as $hc |
        if $uc != $hc then "url and hash counts do not match\($where)" else empty end
      else empty end);
    def check_bin_target($where):
      if bad_strict_rel_path then
        "unsafe path in bin\($where): \(.)"
      elif (test("\\.exe\\z") | not) then
        "unexpected executable in bin\($where) (must be a lowercase .exe): \(.)"
      elif ((split("/") | map(split("\\")) | flatten | last | ascii_downcase) as $base | (disallowed_bin_names | index($base) != null)) then
        "disallowed system executable in bin\($where): \(.)"
      else
        empty
      end;
    def check_bin_alias($where):
      if (type != "string") or (. == "") or (test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z") | not) then
        "unsafe bin alias\($where): \(.)"
      elif test("\\.(bat|cmd|ps1|vbs|vbe|js|jse|wsf|wsh|msi|scr|com|pif|hta|dll|sh)\\z"; "i") then
        "unexpected executable extension in bin alias\($where): \(.)"
      else
        empty
      end;
    def check_bin($val; $where):
      if ($val | type) == "string" then
        if $val == "" then "missing bin\($where)"
        else ($val | check_bin_target($where)) end
      elif ($val | type) == "array" then
        if ($val | length) == 0 then "bin\($where) must be non-empty"
        else
          $val[] |
          if type == "string" then
            check_bin_target($where)
          elif type == "array" then
            if length == 2 and (.[0] | type) == "string" and (.[1] | type) == "string" then
              (.[0] | check_bin_target($where)),
              (.[1] | check_bin_alias($where))
            else
              "bin tuple\($where) must be [target, alias] strings without extra arguments"
            end
          else
            "bin\($where) entries must be strings or [target, alias] pairs"
          end
        end
      else
        "bin\($where) must be a non-empty string or array"
      end;
    def check_extract_field($o; $k; $where; $seg_re):
      if ($o | has($k)) then
        $o[$k] as $v |
        if ($v | type) == "string" then
          if ($v | bad_rel_path($seg_re)) then "unsafe path in \($k)\($where): \($v)" else empty end
        elif ($v | type) == "array" then
          if ($v | length) == 0 then "\($k)\($where) must not be empty"
          else
            $v[] | if bad_rel_path($seg_re) then "unsafe path in \($k)\($where): \(.)" else empty end
          end
        else
          "\($k)\($where) must be a string or array of strings"
        end
      else empty end;
    def check_license:
      if (has("license") | not) or (.license == null) or (.license == "") then
        "missing license"
      elif (.license | is_nonempty_str) then
        empty
      elif (.license | type) == "object" then
        (if (.license.identifier? | is_nonempty_str) then empty else "license.identifier must be a non-empty string" end),
        (if (.license | has("url")) then
          if (.license.url | is_https_url) then empty else "license.url must be an https:// URL: \(.license.url)" end
        else empty end)
      else
        "license must be a non-empty string or object"
      end;
    def check_checkver:
      if has("checkver") then
        if (.checkver | type) == "object" then
          (if (.checkver | has("url")) and (.checkver.url | is_https_url | not) then
            "checkver.url must be an https:// URL: \(.checkver.url)"
          else empty end),
          ([.checkver | .. | strings | select(test("\\Ahttp://"; "i"))] | .[] | "plaintext http:// URL in checkver: \(.)")
        elif (.checkver | type) == "string" then
          if (.checkver | test("://")) and (.checkver | is_https_url | not) then
            "checkver must be an https:// URL: \(.checkver)"
          else empty end
        else
          "checkver must be a string or object"
        end
      else empty end;
    def check_autoupdate:
      if has("autoupdate") then
        if (.autoupdate | type) != "object" then
          "autoupdate must be an object"
        else
          (if (.autoupdate | has("url")) then check_url(.autoupdate.url; " under autoupdate") else empty end),
          check_extract_field(.autoupdate; "extract_dir"; " under autoupdate"; "\\A[A-Za-z0-9._$-]+\\z"),
          check_extract_field(.autoupdate; "extract_to"; " under autoupdate"; "\\A[A-Za-z0-9._$-]+\\z"),
          (if (.autoupdate | has("hash")) and ((.autoupdate.hash | type) == "object") and (.autoupdate.hash | has("url")) then
            if (.autoupdate.hash.url | is_https_url) then empty
            else "autoupdate.hash.url must be an https:// URL: \(.autoupdate.hash.url)" end
          else empty end),
          (if (.autoupdate | has("architecture")) and ((.autoupdate.architecture | type) == "object") then
            .autoupdate.architecture | to_entries[] | .key as $a |
            if (.value | type) == "object" then
              (if (.value | has("url")) then check_url(.value.url; " under autoupdate.architecture.\($a)") else empty end),
              check_extract_field(.value; "extract_dir"; " under autoupdate.architecture.\($a)"; "\\A[A-Za-z0-9._$-]+\\z"),
              check_extract_field(.value; "extract_to"; " under autoupdate.architecture.\($a)"; "\\A[A-Za-z0-9._$-]+\\z"),
              (if (.value | has("hash")) and ((.value.hash | type) == "object") and (.value.hash | has("url")) then
                if (.value.hash.url | is_https_url) then empty
                else "autoupdate.architecture.\($a).hash.url must be an https:// URL: \(.value.hash.url)" end
              else empty end)
            else empty end
          else empty end),
          ([.autoupdate | .. | strings | select(test("\\Ahttp://"; "i"))] | .[] | "plaintext http:// URL in autoupdate: \(.)")
        end
      else empty end;

    if type != "object" then
      "manifest must be a JSON object"
    else
      (if (has("version") | not) or (.version == null) or (.version == "") then "missing version"
       elif (.version | is_semver | not) then "version must be valid semver: \(.version)"
       else empty end),
      (if (has("description") | not) or (.description == null) or (.description == "") then "missing description"
       elif (.description | is_nonempty_str | not) then "description must be a non-empty string"
       else empty end),
      (if (has("homepage") | not) or (.homepage == null) or (.homepage == "") then "missing homepage"
       elif (.homepage | is_https_url | not) then "homepage must be an https:// URL: \(.homepage)"
       else empty end),
      check_license,
      check_extract_field(.; "extract_dir"; ""; "\\A[A-Za-z0-9._-]+\\z"),
      check_extract_field(.; "extract_to"; ""; "\\A[A-Za-z0-9._-]+\\z"),
      check_checkver,
      check_autoupdate,
      (if has("bin") then check_bin(.bin; "") else empty end),
      (if has("architecture") then
        (if has("url") then check_url(.url; "") else empty end),
        (if has("hash") then check_hash(.hash; "") else empty end),
        if (.architecture | type) == "object" and (.architecture | length) > 0 then
          (. as $root | .architecture | to_entries[] | .key as $a |
            if (.value | type) != "object" then
              "architecture.\($a) must be an object"
            else
              check_url_hash_pair(.value; " under architecture.\($a)"),
              check_extract_field(.value; "extract_dir"; " under architecture.\($a)"; "\\A[A-Za-z0-9._-]+\\z"),
              check_extract_field(.value; "extract_to"; " under architecture.\($a)"; "\\A[A-Za-z0-9._-]+\\z"),
              (if (.value | has("bin")) then check_bin(.value.bin; " under architecture.\($a)")
               elif ($root | has("bin") | not) then "missing bin under architecture.\($a)"
               else empty end)
            end)
        else
          "architecture must be a non-empty object"
        end
      else
        check_url_hash_pair(.; " (top level, no architecture block)"),
        (if (has("bin") | not) then "missing bin" else empty end)
      end)
    end
  ' "$f"); then
    echo "FAIL: $f: jq filter error"
    fail=1
    continue
  fi
  if [ -n "$problems" ]; then
    printf '%s\n' "$problems" | while IFS= read -r p; do echo "FAIL: $f: $p"; done
    fail=1
  else
    echo "ok: $f"
  fi
done
[ "$found" -gt 0 ] || echo "lint-manifests: no manifests in $dir/ yet (the release commits bucket/busbar.json)"
exit "$fail"
