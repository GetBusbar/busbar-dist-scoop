def escape_display_controls:
  gsub("(?<control>[\u0080-\u009f\u2028\u2029])";
    if .control == "\u2028" then "\\u2028"
    elif .control == "\u2029" then "\\u2029"
    else (.control | explode[0] - 128) as $offset |
      "\\u00\("89"[($offset / 16 | floor):][:1])\("0123456789abcdef"[($offset % 16):][:1])"
    end);
def display: if type == "string" then .[:120] | @json | escape_display_controls else type end;
def display_path: @json | escape_display_controls | .[1:-1];
def reserved_device: (split(".")[0] // "") | ascii_downcase | test("\\A(con|prn|aux|nul|(?:com|lpt)[1-9\u00b9\u00b2\u00b3])\\z");
def path_segments: gsub("\\\\"; "/") | split("/");
def reserved_path: path_segments | any(reserved_device);
def unknown_fields($allowed; $where):
  keys_unsorted[] as $key |
  select($allowed | index($key) == null) |
  "unknown field under \($where): \($key | display)";
def valid_arch: . == "64bit" or . == "32bit" or . == "arm64";

def is_nonempty_str: (type == "string") and test("\\S");
def has_unresolved_placeholder: test("\\$[A-Za-z0-9_]+");
def max_version_length: 256;
def max_bin_length: 512;
def max_bin_count: 64;
def max_extractor_length: 1024;
def max_replace_length: 256;
def max_capture_count: 64;
def is_semver:
  (type == "string") and (length <= max_version_length) and test("\\A(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(\\.(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(\\+[0-9A-Za-z-]+(\\.[0-9A-Za-z-]+)*)?\\z");
def max_url_length: 2048;
def max_url_count: 16;
def is_https_url:
  (type == "string") and
  (length <= max_url_length) and
  (contains("\\") | not) and
  (test("[\"<>|]") | not) and
  (test("[\\x00-\\x1f\\x7f\u0080-\u009f\u2028\u2029]") | not) and
  ([capture("\\Ahttps://(?<host>[A-Za-z0-9.-]+)(?::(?<port>[0-9]+))?([/?#][^[:space:]]*)?\\z")][0] as $url |
    $url != null and
    ($url.host | split(".") | all(test("\\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\z"))) and
    ($url.port == null or ($url.port | tonumber | . >= 1 and . <= 65535)));
def is_sha256:
  (type == "string") and test("\\A[0-9a-f]{64}\\z") and (test("\\A0{64}\\z") | not);
def bad_rel_path($seg_re):
  (type != "string")
  or (. == "")
  or (length > max_bin_length)
  or test("\\A[\\\\/]")
  or test("[\\\\/]\\z")
  or contains(":")
  or test("[\\x00-\\x1f\\x7f]")
  or (path_segments | any(length > 255 or test("[. ]\\z") or (test($seg_re) | not)))
  or reserved_path;
def bad_strict_rel_path: bad_rel_path("\\A[A-Za-z0-9._-]+\\z");
def disallowed_bin_names:
  ["cmd.exe", "powershell.exe", "pwsh.exe", "wscript.exe", "cscript.exe", "mshta.exe",
   "rundll32.exe", "regsvr32.exe", "certutil.exe", "msiexec.exe", "bash.exe", "sh.exe", "wsl.exe",
   "reg.exe", "regedit.exe", "net.exe", "net1.exe", "sc.exe", "schtasks.exe", "wmic.exe",
   "bitsadmin.exe", "curl.exe", "tar.exe", "ssh.exe", "scp.exe", "ftp.exe", "tftp.exe",
   "xcopy.exe", "robocopy.exe", "icacls.exe", "takeown.exe", "attrib.exe", "diskpart.exe",
   "bcdedit.exe", "vssadmin.exe", "whoami.exe", "taskkill.exe", "tasklist.exe", "findstr.exe",
   "forfiles.exe", "pcalua.exe", "explorer.exe", "control.exe", "hh.exe", "odbcconf.exe",
   "installutil.exe", "regasm.exe", "regsvcs.exe", "msbuild.exe", "csc.exe", "vbc.exe",
   "syncappvpublishingserver.exe", "mavinject.exe", "cmstp.exe", "infdefaultinstall.exe",
   "presentationhost.exe", "msdt.exe", "scoop.exe"];
# Scoop saves a download under the leaf before any query. Only a fragment renames it.
def download_filename:
  (split("/") | last // "") | (split("?")[0] // "") | ascii_downcase;
def download_urls: if type == "array" then .[] else . end;
def extractable_filename:
  (test("\\.exe\\z") | not) and
  test("\\.(zip|msi)\\z|\\.(001|7z|bz(ip)?2?|gz|img|iso|lzma|lzh|nupkg|rar|tar|t[abgpx]z2?|t?zst|xz)(\\.[^0-9.]+)?\\z");
def cache_extension: (split("/") | last // "") | [scan("\\.[^.]+\\z")][0] // "";
# SHA-256 (FIPS 180-4). jq has no bitwise operators. Keep words unsigned
# and use a four-bit lookup to XOR eight nibbles per word.
def sha256_xor_table:
  [[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],
   [1,0,3,2,5,4,7,6,9,8,11,10,13,12,15,14],
   [2,3,0,1,6,7,4,5,10,11,8,9,14,15,12,13],
   [3,2,1,0,7,6,5,4,11,10,9,8,15,14,13,12],
   [4,5,6,7,0,1,2,3,12,13,14,15,8,9,10,11],
   [5,4,7,6,1,0,3,2,13,12,15,14,9,8,11,10],
   [6,7,4,5,2,3,0,1,14,15,12,13,10,11,8,9],
   [7,6,5,4,3,2,1,0,15,14,13,12,11,10,9,8],
   [8,9,10,11,12,13,14,15,0,1,2,3,4,5,6,7],
   [9,8,11,10,13,12,15,14,1,0,3,2,5,4,7,6],
   [10,11,8,9,14,15,12,13,2,3,0,1,6,7,4,5],
   [11,10,9,8,15,14,13,12,3,2,1,0,7,6,5,4],
   [12,13,14,15,8,9,10,11,4,5,6,7,0,1,2,3],
   [13,12,15,14,9,8,11,10,5,4,7,6,1,0,3,2],
   [14,15,12,13,10,11,8,9,6,7,4,5,2,3,0,1],
   [15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0]];
def u32: . % 4294967296;
def word_xor($x; $y; $table):
  reduce (1, 16, 256, 4096, 65536, 1048576, 16777216, 268435456) as $place
    (0; . + $place * $table[($x / $place | floor) % 16][($y / $place | floor) % 16]);
def word_and($x; $y; $table): ($x + $y - word_xor($x; $y; $table)) / 2;
def word_rotate($x; $place):
  ($x / $place | floor) + ($x % $place) * (4294967296 / $place);
def word_xor3($x; $y; $z; $table): word_xor(word_xor($x; $y; $table); $z; $table);

def utf8_bytes:
  explode[] |
  if . < 128 then .
  elif . < 2048 then (192 + (. / 64 | floor)), (128 + . % 64)
  elif . < 65536 then (224 + (. / 4096 | floor)), (128 + ((. / 64 | floor) % 64)), (128 + . % 64)
  else (240 + (. / 262144 | floor)), (128 + ((. / 4096 | floor) % 64)),
       (128 + ((. / 64 | floor) % 64)), (128 + . % 64)
  end;
def sha256_schedule($block; $table):
  [range(0; 64; 4) as $i |
    reduce $block[$i:$i + 4][] as $byte (0; . * 256 + $byte)] |
  reduce range(16; 64) as $i
    (.;
     .[$i - 15] as $x | .[$i - 2] as $y |
     word_xor3(word_rotate($x; 128); word_rotate($x; 262144); ($x / 8 | floor); $table) as $s0 |
     word_xor3(word_rotate($y; 131072); word_rotate($y; 524288); ($y / 1024 | floor); $table) as $s1 |
     . + [(.[$i - 16] + $s0 + .[$i - 7] + $s1 | u32)]);
def sha256_block($state; $words; $table):
  [1116352408, 1899447441, 3049323471, 3921009573, 961987163, 1508970993, 2453635748, 2870763221,
   3624381080, 310598401, 607225278, 1426881987, 1925078388, 2162078206, 2614888103, 3248222580,
   3835390401, 4022224774, 264347078, 604807628, 770255983, 1249150122, 1555081692, 1996064986,
   2554220882, 2821834349, 2952996808, 3210313671, 3336571891, 3584528711, 113926993, 338241895,
   666307205, 773529912, 1294757372, 1396182291, 1695183700, 1986661051, 2177026350, 2456956037,
   2730485921, 2820302411, 3259730800, 3345764771, 3516065817, 3600352804, 4094571909, 275423344,
   430227734, 506948616, 659060556, 883997877, 958139571, 1322822218, 1537002063, 1747873779,
   1955562222, 2024104815, 2227730452, 2361852424, 2428436474, 2756734187, 3204031479, 3329325298] as $constants |
  reduce range(0; 64) as $i
    ($state;
     . as [$a, $b, $c, $d, $e, $f, $g, $h] |
     word_xor3(word_rotate($e; 64); word_rotate($e; 2048); word_rotate($e; 33554432); $table) as $sum1 |
     word_xor($g; word_and($e; word_xor($f; $g; $table); $table); $table) as $choose |
     ($h + $sum1 + $choose + $constants[$i] + $words[$i] | u32) as $t1 |
     word_xor3(word_rotate($a; 4); word_rotate($a; 8192); word_rotate($a; 4194304); $table) as $sum0 |
     word_xor(word_and($a; $b; $table); word_and($c; word_xor($a; $b; $table); $table); $table) as $majority |
     [($t1 + $sum0 + $majority | u32), $a, $b, $c, ($d + $t1 | u32), $e, $f, $g]);
def sha256:
  sha256_xor_table as $table |
  [utf8_bytes] as $bytes |
  ($bytes | length) as $size |
  ($size * 8) as $bits |
  ($bytes + [128] + [range(0; (119 - ($size % 64)) % 64) | 0] +
    [range(56; -1; -8) | ($bits / pow(2; .) | floor) % 256]) as $padded |
  reduce range(0; $padded | length; 64) as $i
    ([1779033703, 3144134277, 1013904242, 2773480762, 1359893119, 2600822924, 528734635, 1541459225];
     . as $state |
     sha256_block($state; sha256_schedule($padded[$i:$i + 64]; $table); $table) as $result |
     [range(0; 8) | ($state[.] + $result[.] | u32)]) |
  [ .[] as $word | range(28; -1; -4) |
    (($word / pow(2; .) | floor) % 16) as $digit |
    "0123456789abcdef"[$digit:$digit + 1]
  ] | join("");

def check_fresh_cache_keys($urls; $where):
  [$urls[] | select(is_https_url)] |
  select(length > 1) |
  # cache_path hashes the full URL. Also guard the fragment-free origin key.
  map(. as $url | (cache_extension | ascii_downcase) as $extension |
    (split("#")[0]) as $origin |
    ($origin | sha256 | .[:7] + $extension) as $origin_key |
    {
      origin: $origin_key,
      full: (if $url == $origin then $origin_key else $url | sha256 | .[:7] + $extension end)
    }) |
  [([.[].origin] | group_by(.)[] | select(length > 1) | .[0]),
   ([.[].full] | group_by(.)[] | select(length > 1) | .[0])] |
  unique[] | "duplicate Scoop fresh cache key\($where): \(.)";
def legacy_cache_key:
  # Scoop checks the legacy cache path using the full URL and .NET's \w.
  gsub("(?:[^\\p{L}\\p{Mn}\\p{Nd}\\p{Pc}.\\-]|[\\x{10000}-\\x{10FFFF}])+"; "_") |
  ascii_downcase;
def check_download_url($where):
  if (type == "string") and (length > max_url_length) then
    "url\($where) exceeds maximum length of \(max_url_length) characters: \(. | display)"
  elif is_https_url then
    # Scoop passes the original URL, including any rename fragment, to GetExtension.
    (cache_extension |
      select(test("[<>:\"\\\\|?*\\[\\][:cntrl:]]| \\z")) |
      "invalid Windows Scoop cache filename extension\($where): \(. | display)"),
    (download_filename |
    if reserved_device then
      "invalid Windows download destination filename\($where): reserved Windows device name \(. | display)"
    elif test("[^\\x00-\\x7f]") then
      "non-ASCII download destination filename\($where): \(. | display)"
    elif . == "" or length > 255 or test("[. ]\\z|[<>:\"\\\\|?*\\[\\][:cntrl:]]") then
      "invalid Windows download destination filename\($where): \(. | display)"
    else empty end)
  else "url\($where) must be an https:// URL: \(. | display)" end;
def check_url($val; $where):
  if ($val | type) == "string" then
    $val | check_download_url($where)
  elif ($val | type) == "array" then
    if ($val | length) == 0 then "url\($where) must not be empty"
    elif ($val | length) > max_url_count then
      "url\($where) must not contain more than \(max_url_count) entries"
    else
      (if ($val | length) != ($val | unique | length) then "duplicate url\($where)" else empty end),
      ([$val[] | select(is_https_url and length <= max_url_length) | download_filename] |
        if length != (unique | length) then "duplicate download destination filename\($where)" else empty end),
      ([$val[] | select(is_https_url and length <= max_url_length) | legacy_cache_key] |
        if length != (unique | length) then "duplicate Scoop legacy cache key\($where)" else empty end),
      (if all($val[]; (is_https_url | not) or (length <= max_url_length and (legacy_cache_key | length) <= 255)) then
         check_fresh_cache_keys($val; $where)
       else empty end),
      ($val[] | check_download_url($where))
    end
  else
    "url\($where) must be an https:// URL string or array"
  end;
def check_hash($val; $where):
  if ($val | type) == "string" then
    if ($val | is_sha256) then empty
    else "hash\($where) must be a 64-char lowercase hex sha256: \($val | display)" end
  elif ($val | type) == "array" then
    if ($val | length) == 0 then "hash\($where) must not be empty"
    else
      (if ($val | length) != ($val | unique | length) then "duplicate hash\($where)" else empty end),
      ($val[] | if is_sha256 then empty else "hash\($where) must be a 64-char lowercase hex sha256: \(. | display)" end)
    end
  else
    "hash\($where) must be a 64-char lowercase hex sha256 string or array"
  end;
def download_count: if type == "array" then length else 1 end;
def check_cache_filename($version; $where):
  select(($version | is_semver) and ((type == "string") or (type == "array" and length <= max_url_count))) |
  download_urls |
  select(is_https_url and length <= max_url_length) |
  ($file | split("/") | last | sub("\\.json$"; "")) as $app |
  "\($app)#\($version)#" as $prefix |
  (legacy_cache_key |
    select(($prefix + . + ".download" | length) > 255) |
    "Scoop temporary cache filename exceeds 255 characters\($where)"),
  (cache_extension |
    ($prefix + "0000000" + . + ".download") |
    select((length + ([scan("[\\x{10000}-\\x{10FFFF}]")] | length)) > 255) |
    "Scoop fresh temporary cache filename exceeds 255 characters\($where)");
def check_url_hash_pair($o; $where; $version):
  (if ($o | has("url")) and ($o.url != null) and ($o.url != "") then check_url($o.url; $where) else "missing url\($where)" end),
  ($o.url | check_cache_filename($version; $where)),
  (if ($o | has("hash")) and ($o.hash != null) and ($o.hash != "") then check_hash($o.hash; $where) else "missing hash\($where)" end),
  (if ($o | has("url")) and ($o | has("hash"))
      and ((($o.url | type) == "string") or (($o.url | type) == "array"))
      and ((($o.hash | type) == "string") or (($o.hash | type) == "array")) then
    if ($o.url | download_count) != ($o.hash | download_count) then
      "url and hash counts do not match\($where)"
    else empty end
  else empty end);
def check_bin_target($where):
  if type == "string" and (length > max_bin_length) then
    "unsafe path in bin\($where): \(. | display)"
  elif type == "string" and reserved_path then
    "reserved Windows device name in bin\($where): \(. | display)"
  elif bad_strict_rel_path then
    "unsafe path in bin\($where): \(. | display)"
  elif (test("\\.exe\\z") | not) then
    "unexpected executable in bin\($where) (must be a lowercase .exe): \(. | display)"
  elif ((path_segments | last | ascii_downcase) as $base | (disallowed_bin_names | index($base) != null)) then
    "disallowed system executable in bin\($where): \(. | display)"
  else
    empty
  end;
def check_bin_alias($where):
  if (type != "string") or (length > max_bin_length) or (test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z") | not) or test("[. ]\\z") then
    "unsafe bin alias\($where): \(. | display)"
  elif reserved_device then
    "reserved Windows device name in bin alias\($where): \(. | display)"
  elif (((ascii_downcase | sub("\\.exe\\z"; "")) + ".exe") as $base |
        (disallowed_bin_names | index($base) != null)) then
    "disallowed system executable in bin alias\($where): \(. | display)"
  elif test("\\.(bat|cmd|ps1|vbs|vbe|js|jse|wsf|wsh|msi|scr|com|pif|hta|dll|sh)\\z"; "i") then
    "unexpected executable extension in bin alias\($where): \(. | display)"
  else
    empty
  end;
def bin_shim_names:
  (if type == "array" then .[:max_bin_count][] else . end) |
  if type == "string" then
    if length > max_bin_length then empty
    else (path_segments | last // empty) | ascii_downcase | sub("\\.exe\\z"; "") end
  elif type == "array" then .[1] | strings | select(length <= max_bin_length) | ascii_downcase
  else empty end;
def decode_percent:
  gsub("(?<bytes>%[0-7][0-9a-f]|%[cd][0-9a-f]%[89ab][0-9a-f]|%e[0-9a-f](?:%[89ab][0-9a-f]){2}|%f[0-4](?:%[89ab][0-9a-f]){3})|%[89a-f][0-9a-f]";
    if .bytes == null then "\ufffd"
    else
      [.bytes | ascii_downcase | scan("[0-9a-f]") | . as $digit | "0123456789abcdef" | index($digit)] as $hex |
      [$hex | range(0; length; 2) as $i | .[$i] * 16 + .[$i + 1]] as $bytes |
      (reduce $bytes[1:][] as $byte
        ($bytes[0] % ([256, 128, 32, 16, 8][$bytes | length]); . * 64 + ($byte % 64))) |
      if . < [0, 0, 128, 2048, 65536][$bytes | length] or
         . > 1114111 or (. >= 55296 and . <= 57343) then "\ufffd"
      else [.] | implode end
    end; "i");
def url_source_filename:
  ((split("#")[0] // "") | split("?")[0] // "") | (split("/") | last // "") | decode_percent | ascii_downcase;
# Any query value can name the asset that the server returns, as in dl?file=busbar-linux.zip&x=1.
def query_filenames:
  (split("#")[0] // "") | split("?")[1:][] | decode_percent |
  split("[?&;=/\\\\]"; null)[] | select(contains(".")) | ascii_downcase;
def is_non_windows_download:
  [url_source_filename, download_filename, query_filenames] | any(
    test("(?i)(?:^|[-_.])(?:linux|darwin|macos|freebsd|openbsd|netbsd)(?:[-_.]|$)|\\.(?:tar\\.(?:gz|bz2|xz|zst)|t[gbx]z|tar)\\z")
  );
def is_approved_busbar_download_url:
  test("\\Ahttps://(?:getbusbar\\.com(?::[0-9]+)?/|github\\.com/GetBusbar/[A-Za-z0-9._-]+/releases/download/[^/?#]+/[^/?#]+(?:[?#].*)?\\z)"; "i") and
  # Scoop's handle_special_urls rewrites URLs containing sourceforge.net/projects/ or fosshub.com/ anywhere.
  (test("(?:sourceforge\\.net/projects?/|fosshub\\.com/)"; "i") | not) and
  ((decode_percent | test("(?:sourceforge\\.net/projects?/|fosshub\\.com/)"; "i")) | not) and
  (($ARGS.named.release != "1") or (contains("?") | not)) and
  ((split("#")[0] | split("?")[0] | sub("\\Ahttps://[^/]+"; ""; "i") | split("/")) |
    all(test("\\A(?:\\.|%2e){1,2}\\z"; "i") | not));
def is_wrong_arch_download($where):
  [url_source_filename, download_filename, query_filenames] | any(
    if ($where | test("arm64")) then
      test("(?i)(?:^|[-_.])(?:x86[_-]?64|amd64|x64|i[3-6]86|x86(?![_-]?64)|win32|thumb[a-z0-9]*|armv[0-9]+[a-z0-9]*|arm32|riscv[0-9]*|ppc[a-z0-9]*|mips[a-z0-9]*|s390x|loongarch[0-9]*)(?:[-_.]|$)")
    elif ($where | test("32bit")) then
      test("(?i)(?:^|[-_.])(?:x86[_-]?64|amd64|x64|win64|aarch64|arm[a-z0-9]*|thumb[a-z0-9]*|riscv[0-9]*|ppc[a-z0-9]*|mips[a-z0-9]*|s390x|loongarch[0-9]*)(?:[-_.]|$)")
    elif ($where | test("64bit")) then
      test("(?i)(?:^|[-_.])(?:aarch64|arm[a-z0-9]*|thumb[a-z0-9]*|riscv[0-9]*|ppc[a-z0-9]*|mips[a-z0-9]*|s390x|loongarch[0-9]*|i[3-6]86|x86(?![_-]?64)|win32)(?:[-_.]|$)")
    else
      # Root/top-level downloads apply to every architecture, so explicit arch assets belong under architecture.
      test("(?i)(?:^|[-_.])(?:x86[_-]?64|amd64|x64|win64|aarch64|arm[a-z0-9]*|thumb[a-z0-9]*|riscv[0-9]*|ppc[a-z0-9]*|mips[a-z0-9]*|s390x|loongarch[0-9]*|i[3-6]86|x86(?![_-]?64)|win32)(?:[-_.]|$)")
    end
  );
def check_bin_shims($names; $where):
  (if any($names[]; length == 0) then "empty derived bin shim name\($where)"
   else empty end),
  (if ($names | length) != ($names | unique | length) then "duplicate bin shim name\($where)"
   else empty end),
  (if any($names[]; (. + ".shim" | length) > 255) then "bin shim filename exceeds 255 characters\($where)"
   else empty end),
  (if (($file | split("/") | last) == "busbar.json") and
      (any($names[]; . == "busbar") | not) then
    "busbar.json must expose a busbar shim\($where)"
   else empty end),
  (if ($ARGS.named.release == "1") then
     ($file | split("/") | last) as $manifest_name |
     (if ($manifest_name != "busbar.json") and any($names[]; . == "busbar") then
        "only busbar.json may expose a busbar shim\($where)"
      else empty end),
     (if ($manifest_name != "busbar-lite.json") and any($names[]; . == "busbar-lite") then
        "only busbar-lite.json may expose a busbar-lite shim\($where)"
      else empty end),
     (if ($manifest_name != "busbar-migrate.json") and any($names[]; . == "busbar-migrate") then
        "only busbar-migrate.json may expose a busbar-migrate shim\($where)"
      else empty end)
   else empty end);
def check_bin($val; $where):
  if ($val | type) == "string" then
    if $val == "" then "missing bin\($where)"
    else check_bin_shims([$val | bin_shim_names]; $where), ($val | check_bin_target($where)) end
  elif ($val | type) == "array" then
    if ($val | length) == 0 then "bin\($where) must be non-empty"
    elif ($val | length) > max_bin_count then "bin\($where) must not contain more than \(max_bin_count) entries"
    else
      check_bin_shims([$val | bin_shim_names]; $where),
      ($val[] |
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
      end)
    end
  else
    "bin\($where) must be a non-empty string or array"
  end;
def bin_targets:
  download_urls | if type == "array" then .[0] else . end | strings;
def url_embedded_versions($ver):
  ($ver | split("+")[0] // "") as $want_base |
  ((split("#")[0] // "") | split("?")[0] // "" | sub("\\Ahttps://[^/]+"; "") | split("/") | map(select(length > 0) | decode_percent)) as $segs |
  [
    # Directory segments: exact tag/version segment like /v1.6.0/, /1.6.0-rc.1/, or /v1.6.0+build.1/.
    ($segs[:-1][] |
      capture("\\A[vV]?(?<ver>(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)(?:-(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(?:\\+[0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*)?)\\z") |
      .ver | select(if ($ver | length) == 0 then true elif contains("+") then . != $ver else . != $want_base end)),
    # Filename segment: strip exact matches of $ver followed by end-of-stem or a target/arch token,
    # then flag any remaining embedded X.Y.Z (with prerelease/+build) that disagrees with $ver.
    ($ver | gsub("(?<m>[.+])"; "\\" + .m)) as $ver_re |
    "(?i:(?:windows|win(?:32|64)?|x86(?:[_-]?64)?|x64|amd64|i[3-6]86|aarch64|arm(?:64|32|v[0-9]+[a-z0-9]*)?|pc|msvc|gnu|mingw|cygwin|static|portable|setup|installer|bin|cli)(?:\\z|[-_]))" as $target_tok |
    (($segs[-1] // "") |
      sub("(?:\\.tar\\.(?:gz|xz|bz2|zst)|\\.(?:zip|exe|msi|7z|rar|nupkg|tgz|txz|tbz2|whl))\\z"; ""; "i") |
      (if ($ver | length) > 0 then
         gsub("(?<sep>\\A|[-_])[vV]?\($ver_re)(?=\\z|[-_]\($target_tok))"; .sep)
       else . end) |
      scan("(?:\\A|[-_])[vV]?((?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)(?:-(?!\($target_tok))(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*)(?:\\.(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*))*)*(?:\\+(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*)(?:\\.(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*))*(?:-(?!\($target_tok))(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*)(?:\\.(?:[0-9A-Za-z]+|-+[0-9A-Za-z]*))*)*)?)(?=\\z|[-_])") |
      .[0] | select(if ($ver | length) == 0 then true elif contains("+") then . != $ver else . != $want_base end))
  ] | unique;
def check_url_version($url; $ver; $where):
  select(($ver | is_semver) and ((($url | type) == "string") or (($url | type) == "array" and ($url | length) <= max_url_count))) |
  ($url | download_urls | strings | select(is_https_url and length <= max_url_length) |
    url_embedded_versions($ver)[] |
    "url\($where) references version \(. | display) instead of manifest version \($ver | display)");
def check_download_contents($url; $bin; $extract_dir; $where):
  [$url | download_urls] as $urls |
  select(($urls | length) > 0 and ($urls | length) <= max_url_count and all($urls[]; is_https_url and length <= max_url_length)) |
  ($urls[] | select(is_non_windows_download) |
    "non-Windows download asset\($where): \(. | display)"),
  ($urls[] | select(is_wrong_arch_download($where)) |
    "wrong-architecture download asset\($where): \(. | display)"),
  (if ($where | contains("autoupdate") | not) then
    ($urls[] | select(has_unresolved_placeholder) |
      "url\($where) contains an unexpanded placeholder: \(. | display)")
   else empty end),
  # Every bucket manifest ships through the official channel, not only busbar.json.
  ($urls[] | select(is_approved_busbar_download_url | not) |
    "url\($where) must use an approved Busbar download host (getbusbar.com or github.com/GetBusbar): \(. | display)"),
  [$urls[] | download_filename] as $filenames |
  ([$filenames[] | select(extractable_filename)] | length) as $extractable |
  (if $extractable == 0 then
    ($bin | bin_targets) as $target |
    select($filenames | index($target | ascii_downcase) == null) |
    "bin target does not match a download destination filename\($where): \($target | display)"
  else empty end),
  (if ($extract_dir | type == "string" or type == "array") and
      ($extract_dir | download_count) > $extractable then
    "extract_dir has more entries than extractable downloads\($where)"
  else empty end);
def check_extract_field($o; $k; $where; $seg_re):
  if ($o | has($k)) then
    $o[$k] as $v |
    if ($v | type) == "string" then
      if ($v | bad_rel_path($seg_re)) then "unsafe path in \($k)\($where): \($v | display)" else empty end
    elif ($v | type) == "array" then
      if ($v | length) == 0 then "\($k)\($where) must not be empty"
      else
        $v[] | if bad_rel_path($seg_re) then "unsafe path in \($k)\($where): \(. | display)" else empty end
      end
    else
      "\($k)\($where) must be a string or array of strings"
    end
  else empty end;
def has_terminal_controls:
  test("[\\x00-\\x08\\x0b-\\x1f\\x7f\u0080-\u009f\u2028\u2029]");
def check_license:
  if (has("license") | not) or (.license == null) or (.license == "") then
    "missing license"
  elif (.license | is_nonempty_str) then
    # `scoop info` prints the license verbatim to the console.
    if (.license | has_terminal_controls) then "license contains disallowed control characters" else empty end
  elif (.license | type) == "object" then
    (.license | unknown_fields(["identifier", "url"]; "license")),
    (if (.license.identifier? | is_nonempty_str | not) then "license.identifier must be a non-empty string"
     elif (.license.identifier | has_terminal_controls) then "license.identifier contains disallowed control characters"
     else empty end),
    (if (.license | has("url")) then
      if (.license.url | is_https_url) then empty else "license.url must be an https:// URL: \(.license.url | display)" end
    else empty end)
  else
    "license must be a non-empty string or object"
  end;
def regex_comment: "\\(\\?#[^)]*\\)";
def has_oniguruma_syntax:
  "(?:L[ultmo]?|M[nce]?|N[dlo]?|P[cdseifo]?|S[mcko]?|Z[slp]?|C[cfson]?)" as $category |
  "(?:c[A-Za-z]|[pP]\\{\($category)\\}|u[0-9A-Fa-f]{4}|x[0-9A-Fa-f]{2})" as $shared_payload |
  "k<\\w+>" as $named_backref |
  # Atomic: a second parse of each escape makes an unterminated class exponential.
  "(?>\\\\(?:\($shared_payload)|\($named_backref)|[\\s\\S]))" as $escape |
  "\\\\(?:\($shared_payload)|[abdefnrstvwDSW])" as $class_escape |
  "(?:\($class_escape)|\\\\(?:[ABGZz]|\($named_backref)))" as $allowed_escape |
  "\\A\\\\[\\p{L}\\p{Mn}\\p{Pc}]" as $word_escape |
  "\\[:\\^?[A-Za-z]+:\\]" as $posix_class |
  "(?:[*+?]|\\{[0-9]+(?:,[0-9]*)?\\})\\+" as $possessive |
  "\\(\\?~" as $absent_group |
  # .NET treats `(?<a-b>...)` and `(?'a-b'...)` as balancing groups requiring a defined `b`,
  # and rejects Python/Oniguruma `(?P<name>...)` / `(?P=name)` and `(*VERB)` syntax.
  "\\((?:\\?(?:<(?![=!])[^>]*-[^>]*>|'[^']*-[^']*'|P[<=])|\\*[A-Za-z_])" as $non_dotnet_group |
  # Consume escapes, classes, and comments before checking group and quantifier syntax.
  any(scan("\($escape)|\\[\\^?\\]?(?:\($escape)|\($posix_class)|[^\\\\\\]])*\\]|\(regex_comment)|\($possessive)|\($absent_group)|\($non_dotnet_group)");
    (test($word_escape) and (test("\\A\($allowed_escape)\\z") | not)) or
    test("\\A(?:\($possessive)|\($absent_group)|\($non_dotnet_group))\\z") or
    (startswith("[") and any(scan("\($escape)|\($posix_class)");
      (test($word_escape) and (test("\\A\($class_escape)\\z") | not)) or
      test("\\A\($posix_class)\\z"))));
def is_regex($flags):
  is_nonempty_str and (length <= max_extractor_length) and (has_oniguruma_syntax | not) and
  (. as $pattern | try ("" | test($pattern; $flags) | true) catch false);
def is_regex: is_regex("");
def regex_captures:
  # The empty alternative lets jq report the compiled capture slots without sample input.
  ("|" + .) as $pattern | "" | match($pattern).captures;
def capture_count($groups; $names):
  ([$groups[] | select(.name == null)] | length) + ($names | length);
def has_capture: regex_captures | any(.name == null or (.name | ascii_downcase) == "version");

def xpath_name: "[\\p{L}_][\\p{L}\\p{M}\\p{N}_.\u00b7\u203f\u2040-]*";
def xpath_qname: xpath_name + "(?::" + xpath_name + ")?";
def xpath_tokens:
  "[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+" as $number |
  xpath_qname as $name |
  " +|'[^']*'|\"[^\"]*\"|\($name)(?::\\*)?|\($number)|//|\\.\\.|::|!=|<=|>=|[][()/.,@*|=<>+\\-]" as $token |
  [scan($token)] as $tokens |
  if ($tokens | join("")) == . then $tokens | map(select(startswith(" ") | not))
  else error("invalid XPath token") end;

# Expression parsers also report whether their result is a node-set.
def xpath_take($token):
  if .[0] == $token then .[1:] else error("expected XPath token") end;
def xpath_node_type:
  . == "node" or . == "text" or . == "comment" or . == "processing-instruction";
def xpath_arity:
  {
    last: [0, 0], position: [0, 0], count: [1, 1], id: [1, 1],
    "local-name": [0, 1], "namespace-uri": [0, 1], name: [0, 1],
    string: [0, 1], concat: [2, null], "starts-with": [2, 2],
    contains: [2, 2], "substring-before": [2, 2], "substring-after": [2, 2],
    substring: [2, 3], "string-length": [0, 1], "normalize-space": [0, 1],
    translate: [3, 3], boolean: [1, 1], not: [1, 1], "true": [0, 0],
    "false": [0, 0], lang: [1, 1], number: [0, 1], sum: [1, 1],
    floor: [1, 1], ceiling: [1, 1], round: [1, 1]
  }[.];
def xpath_expr:
  def nodes($depth): {rest: ., nodes: true, unsupported_node: false, min_depth: $depth};
  def predicates:
    if .[0] == "[" then
      .[1:] | xpath_expr | .rest | xpath_take("]") | predicates
    else . end;
  def node_test:
    if .[1] == "(" and (.[0] | xpath_node_type) then
      if .[0] == "processing-instruction" and (.[2] // "" | test("\\A['\"]")) then
        .[3:] | xpath_take(")")
      else .[2:] | xpath_take(")") end
    elif .[0] == "*" or (.[0] // "" | test("\\A(?:\(xpath_qname)|\(xpath_name):\\*)\\z")) then .[1:]
    else error("expected XPath node test") end;
  def step($prev_depth; $prev_unsupported):
    if .[0] == "." then
      .[1:] | nodes($prev_depth) | .unsupported_node = $prev_unsupported
    elif .[0] == ".." then
      .[1:] | nodes(if $prev_depth > 0 then $prev_depth - 1 else 0 end)
    else
      (if .[0] == "@" then {axis: "attribute", rest: .[1:]}
       elif .[1] == "::" then
         if .[0] | IN("ancestor", "ancestor-or-self", "attribute", "child", "descendant",
                      "descendant-or-self", "following", "following-sibling", "namespace",
                      "parent", "preceding", "preceding-sibling", "self")
         then {axis: .[0], rest: .[2:]} else error("unknown XPath axis") end
       else {axis: "child", rest: .} end) as $step |
      $step.axis as $axis |
      $step.rest |
      (.[1] == "(" and (.[0] | IN("text", "comment", "processing-instruction"))) as $unsupported_node |
      (.[1] == "(" and .[0] == "node") as $any_node |
      (($axis == "self" or $axis == "descendant-or-self") and $any_node) as $preserves_node |
      (if $axis == "self" then
         $prev_depth
       elif $axis == "parent" then
         if $any_node then (if $prev_depth > 0 then $prev_depth - 1 else 0 end)
         else (if $prev_depth > 2 then $prev_depth - 1 else 1 end) end
       elif $axis == "ancestor" or $axis == "ancestor-or-self" then
         if $any_node then 0 else 1 end
       elif $axis == "descendant-or-self" then
         if $any_node then $prev_depth else (if $prev_depth > 1 then $prev_depth else 1 end) end
       elif $axis == "child" or $axis == "descendant" then
         $prev_depth + 1
       elif $axis == "attribute" then
         (if $prev_depth < 1 then 1 else $prev_depth end) + 1
       else
         1
       end) as $next_depth |
      node_test | predicates | nodes($next_depth) |
      .unsupported_node = (if $preserves_node then $prev_unsupported else $unsupported_node end)
    end;
  def path_tail:
    if .rest[0] == "/" or .rest[0] == "//" then
      .min_depth as $prev_depth |
      .unsupported_node as $prev_unsupported |
      .rest[1:] | step($prev_depth; $prev_unsupported) | path_tail
    else . end;
  def args($types):
    xpath_expr | ($types + [.nodes]) as $arg_types |
    if .rest[0] == "," then .rest[1:] | args($arg_types)
    else {types: $arg_types, rest: .rest} end;
  def scalar: {rest: ., nodes: false};
  def filter_tail:
    if .nodes then .rest |= predicates | path_tail else . end;
  def operand:
    if .[0] == "/" then
      .[1:] | if .[0] | IN(null, ")", "]", ",", "|", "=", "!=", "<", ">", "<=", ">=", "+", "-")
              then nodes(0) else step(0; false) | path_tail end
    elif .[0] == "//" then .[1:] | step(0; false) | path_tail
    elif .[0] == "(" then .[1:] | xpath_expr | .rest |= xpath_take(")") | filter_tail
    elif (.[0] // "" | test("\\A(?:['\"0-9]|\\.[0-9])")) then
      .[1:] | scalar
    elif .[1] == "(" and (.[0] | (xpath_node_type | not) and test("\\A\(xpath_qname)\\z")) then
      .[0] as $function |
      ($function | xpath_arity) as $arity |
      .[2:] | (if .[0] == ")" then {types: [], rest: .} else args([]) end) |
      (.types | length) as $count |
      if $arity != null and $count >= $arity[0] and ($arity[1] == null or $count <= $arity[1]) and
        (($function | IN("count", "sum", "local-name", "namespace-uri", "name") | not) or all(.types[]; .)) then
        {rest: (.rest | xpath_take(")")), nodes: ($function == "id"), unsupported_node: false, min_depth: 1} | filter_tail
      else error("invalid XPath function or arguments") end
    else step(0; false) | path_tail end;
  def union_tail:
    if .rest[0] == "|" then
      .nodes as $left_nodes |
      .unsupported_node as $left_unsupported |
      .min_depth as $left_depth |
      .rest[1:] | operand |
      if $left_nodes and .nodes then
        .unsupported_node = ($left_unsupported or .unsupported_node) |
        .min_depth = ([$left_depth, .min_depth] | min) |
        union_tail
      else error("XPath union requires node-sets") end
    else . end;
  def union_expr: operand | union_tail;
  def unary_expr:
    if .[0] == "-" then .[1:] | unary_expr | .nodes = false
    else union_expr end;
  def binary_tail:
    if .rest[0] | IN("or", "and", "=", "!=", "<", ">", "<=", ">=", "+", "-", "*", "div", "mod")
    then .rest[1:] | unary_expr | .nodes = false | binary_tail else . end;
  unary_expr | binary_tail;
def is_xpath:
  is_nonempty_str and (length <= max_extractor_length) and (test("[[:cntrl:]]") | not) and
  (try (xpath_tokens | xpath_expr | .nodes and (.unsupported_node | not) and (.min_depth > 0) and (.rest | length == 0)) catch false);

def jsonpath_int64:
  (if startswith("-") then "9223372036854775808" else "9223372036854775807" end) as $limit |
  sub("^-?0*"; "") |
  length < 19 or (length == 19 and . <= $limit);
def has_numbered_backreference:
  # Consume escapes, bracket expressions, and comments as whole tokens.
  "\\\\(?:[1-9][0-9]*|[kg](?:<[0-9]+>|\\{[0-9]+\\}|'[0-9]+'))" as $numbered |
  any(scan("\\[\\^?\\]?(?:\\\\.|[^\\\\\\]])*\\]|\(regex_comment)|\($numbered)|\\\\.");
    test("\\A\($numbered)\\z"));
def is_jsonpath_regex($flags):
  # Newtonsoft x is ExplicitCapture. Oniguruma m enables dot-all and s
  # disables line anchors, so translate Newtonsoft s and the absence of m.
  ((if $flags | contains("i") then "i" else "" end) +
   (if $flags | contains("s") then "m" else "" end) +
   (if $flags | contains("m") then "" else "s" end)) as $jq_flags |
  (($flags | contains("x") | not) or (has_numbered_backreference | not)) and
  is_regex($jq_flags);
def is_jsonpath:
  # Scoop uses Newtonsoft.Json, whose quoted keys and strings use single quotes.
  "'(?:[^'\\\\]|\\\\[btnfr\\\\\"'/])*'" as $quoted |
  "[\\p{L}\\p{M}\\p{N}_$-]+" as $property |
  "-?[0-9]+" as $index |
  "[0-9]+" as $nonnegative |
  "(?:\($index))?" as $slice_operand |
  "(?:\($nonnegative)(?: *, *\($nonnegative))*|\($slice_operand) *: *\($slice_operand)(?: *: *\($slice_operand))?)" as $numeric |
  "\\[ *(?:\\*|\($quoted)(?: *, *\($quoted))*|\($numeric)) *\\]" as $subscript |
  "(?:\\.\\.?(?:\($property)|\\*)|(?:\\.\\.)?\($subscript))" as $step |
  "[@$]\($step)*" as $reference |
  "\($index)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?" as $number |
  "(?:\($reference)|\($quoted)|true|false|null)" as $other_value |
  "(?:\($other_value)|\($number))" as $value |
  # Newtonsoft includes an adjacent boolean operator in the numeric token.
  "(?:\($other_value)|\($number)(?= |[)\\]]))" as $right_value |
  "(?:[^/\\\\]|\\\\.)+" as $pattern |
  "/\($pattern)/[imsx]*" as $regex |
  "(?:\($reference)|\($value) *(?:(?:===?|!==?|<>|<=?|>=?) *\($right_value)|=~ *\($regex)))" as $condition |
  "(?:\\.\\.)?\\[ *\\?\\( *\($condition)(?: *(?:&&|\\|\\|) *\($condition))* *\\) *\\]" as $filter |
  is_nonempty_str and (length <= max_extractor_length) and (test("[\\x00-\\x1f\\x7f]") | not) and
  (try (
    test("\\A\\$(?:\($step)|\($filter))+\\z") and
    # Scan whole literals so their contents are never mistaken for selectors.
    all(scan("\($quoted)|/(\($pattern))/([imsx]*)|\\[ *(\($numeric)) *\\]");
      if .[0] != null then .[1] as $flags | .[0] | is_jsonpath_regex($flags)
      elif .[2] != null then .[2] |
        all(scan($index) | tonumber; . >= -2147483648 and . <= 2147483647) and
        ((split(":") | length == 3) and test(": *-?0+ *\\z") | not)
      else true end) and
    all(scan("\($quoted)|(\($filter))") | .[0] | select(. != null);
      all(scan("\($quoted)|\($regex)|\($reference)|(\($number))") | .[0] | select(. != null);
        test("[.eE]") or jsonpath_int64))
  ) catch false);

def conflicting_selectors: has("xpath") and (has("jsonpath") or has("jp"));
def check_replace_references($pattern; $replacement):
  if ($replacement | length) > max_replace_length then
    "checkver.replace exceeds maximum length of \(max_replace_length) characters"
  else
  "\\$(?:(?<dollar>\\$)|(?<number>[0-9]+)|\\{(?<braced>\\w+)\\}|[&`'+_])" as $substitution |
  ($replacement | gsub($substitution; .dollar // "") |
    select(test("[^A-Za-z0-9._+-]")) |
    "checkver.replace contains literal characters outside Scoop's version alphabet"),
  (select($pattern | is_regex) |
    (select($pattern | any(scan("\\[\\^?\\]?(?:\\\\.|[^\\\\\\]])*\\]|\(regex_comment)|\\(\\?(?:<[=!]|[=!])|\\\\."); test("\\A\\(\\?(?:<[=!]|[=!])\\z"))) |
      "checkver.replace cannot be combined with lookaround assertions in checkver regex"),
    ($pattern | regex_captures) as $groups |
    ([$groups[] | .name | strings] | unique) as $names |
    capture_count($groups; $names) as $numbered |
    $replacement | scan($substitution) |
    (.[1] // .[2]) | strings | . as $ref |
    select(if test("\\A[0-9]+\\z") then tonumber > $numbered
           else $names | index($ref) == null end) |
    "checkver.replace references nonexistent capture group \($ref | display)")
  end;
def capture_word: "[A-Za-z][A-Za-z0-9]*";
def check_checkver_capture_names:
  regex_captures as $groups |
  ([$groups[] | .name | strings] | unique) as $names |
  if ($groups | length) > max_capture_count then
    "checkver regex defines too many capture groups (maximum \(max_capture_count))"
  elif ($names | length) > max_capture_count then
    "checkver regex defines too many named captures (maximum \(max_capture_count))"
  else
    "[^\\x00-\\x7f]" as $non_ascii |
    ($names | group_by(ascii_downcase)[] | select(length > 1) |
      "checkver capture names collide case-insensitively: \(map(display) | join(", "))"
    ),
    # jq's ASCII folding does not cover Unicode capture names.
    ($names[] | select(test($non_ascii)) as $name |
      ($name | gsub("(?<meta>[][\\\\.^$*+?(){}|])"; "\\" + .meta)) as $literal |
      $names[] | select(length == ($name | length) and ascii_downcase != ($name | ascii_downcase)) |
      select(. > $name or (test($non_ascii) | not)) |
      select(test("\\A\($literal)\\z"; "i")) |
      "checkver capture names collide case-insensitively: \($name | display), \(display)"
    ),
    ($names[] | select(any(scan(capture_word);
      startswith("i") or (. != ascii_upcase and (.[1:] | contains("I"))))) |
      "checkver capture name is locale-sensitive under Turkish title casing: \(display)")
  end;
def github_repo_url:
  type == "string" and test("\\Ahttps://(www\\.)?github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z"; "i");
def github_shorthand_repo_url:
  type == "string" and test("\\Ahttps://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?\\z");
def github_api_url:
  is_https_url and test("\\Ahttps://api\\.github\\.com/repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/releases/latest\\z"; "i");
def github_checkver_regex: "(?:v|V)?([0-9.-]+)";
def check_checkver:
  if has("checkver") then
    .homepage as $homepage |
    .checkver |
    if type == "object" then
      unknown_fields(["url", "github", "jsonpath", "regex", "re", "jp", "xpath", "reverse", "replace"]; "checkver"),
      (if conflicting_selectors then "checkver cannot combine JSONPath and XPath" else empty end),
      (if has("github") and has("xpath") then "checkver.github cannot be combined with checkver.xpath" else empty end),
      (if has("github") and has("url") then "checkver.github cannot be combined with checkver.url" else empty end),
      (if (has("github") | not) then
        if (.url | is_https_url | not) then "checkver.url must be an https:// URL" else empty end
       else empty end),
      (if has("github") and (.github | (github_repo_url or github_api_url) | not) then
        "checkver.github must be a GitHub repository or repository API URL"
       else empty end),
      (if has("github") and (has("jsonpath") or has("jp")) and (.github | github_api_url | not) then
        "checkver.github with jsonpath or jp requires an https://api.github.com/repos/... URL"
       else empty end),
      (. as $check |
        if any(["jsonpath", "jp", "regex", "re", "xpath"][]; . as $key | $check | has($key)) then
          ["jsonpath", "jp", "regex", "re", "xpath"][] as $key |
          select(has($key)) |
          if $key == "regex" or $key == "re" then
            (.replace | type == "string" and length > 0) as $replace |
            .[$key] |
            if is_regex then
              check_checkver_capture_names,
              (if $replace or has_capture then empty
               else "checkver.\($key) must be a valid version extractor" end)
            else "checkver.\($key) must be a valid version extractor" end
          elif (if $key == "xpath" then .[$key] | is_xpath
                else .[$key] | is_jsonpath end) then empty
          else "checkver.\($key) must be a valid version extractor" end
        elif has("github") then empty
        else "checkver requires a version extractor" end),
      (if has("reverse") and (.reverse | type) != "boolean" then "checkver.reverse must be a boolean" else empty end),
      (if has("replace") and (.replace | type) != "string" then
        "checkver.replace must be a string"
      elif (.replace | type == "string" and length > 0) and (has("regex") or has("re") or has("github") | not) then
        "checkver.replace requires regex or re"
      elif (.replace | type == "string" and length > 0) then
        check_replace_references(.re // .regex // github_checkver_regex; .replace)
      else empty end)
    elif type == "string" then
      if . == "github" then
        if ($homepage | github_shorthand_repo_url) then empty
        else "checkver github shorthand requires a GitHub repository homepage" end
      elif (is_regex | not) then
        "checkver string must be a non-empty regex or github shorthand"
      else
        check_checkver_capture_names,
        (if has_capture then empty else "checkver regex must contain a capturing group" end)
      end
    else "checkver must be a string or object" end
  else empty end;

def check_update_hash($where):
  if type != "object" then "\($where) must be an object"
  else
    # A checksum URL suppresses automatic host-based mode selection in Scoop.
    unknown_fields(["mode", "url"]; $where),
    (if has("mode") and .mode != "extract" then
      "\($where).mode must be \"extract\" (or omitted): mode \"download\" uses trust-on-first-use instead of SHA256SUMS"
    else empty end),
    (if (has("url") | not) or (.url | is_nonempty_str | not) then
      "\($where).url must be an https:// URL ending in /SHA256SUMS after expansion"
    elif (.url | length) > max_url_length then
      "\($where).url exceeds maximum length of \(max_url_length) characters"
    else
      # A pinned checksum file has no entry for other versions, so Scoop would fall back to TOFU hashing.
      .url | url_embedded_versions("")[] | "\($where).url contains hardcoded version \(. | display)"
    end)
  end;
def update_samples($current):
  (["1.7.0", "1.2.3-rc.1", "2.0.0", "1.7.0+build.1",
    ($current | select(type == "string" and length > 0 and length <= max_version_length))] | unique[]) as $version |
  ($version | split("-")) as $parts |
  ($parts[0] | split(".")) as $numbers |
  ([$version | capture("(?<matchHead>[0-9]+\\.[0-9]+(?:\\.[0-9]+)?)(?<matchTail>.*)")][0] // {}) +
  {
    version: $version,
    dotVersion: ($version | gsub("[._-]"; ".")),
    underscoreVersion: ($version | gsub("[._-]"; "_")),
    dashVersion: ($version | gsub("[._-]"; "-")),
    cleanVersion: ($version | gsub("[._-]"; "")),
    majorVersion: $numbers[0],
    minorVersion: ($numbers[1] // ""),
    patchVersion: ($numbers[2] // ""),
    buildVersion: ($numbers[3] // ""),
    preReleaseVersion: $parts[-1]
  };
def capture_title_case:
  # .NET treats underscores as word separators and preserves uppercase acronyms.
  gsub("(?<word>\(capture_word))";
    .word | if . == ascii_upcase then . else (.[0:1] | ascii_upcase) + (.[1:] | ascii_downcase) end);
def update_capture_samples:
  (if type == "object" then .re // .regex // (if (.github | is_nonempty_str) then github_checkver_regex else null end)
   elif . == "github" then github_checkver_regex
   elif type == "string" then .
   else null end) |
  if is_regex then
    regex_captures as $groups |
    if ($groups | length) > max_capture_count then {}
    else
      ([$groups[] | select(.name == null)] | length) as $unnamed |
      # Distinct numeric stand-ins also work in URL port positions.
      [($groups[] | .name | strings | capture_title_case),
       (range(1; $unnamed + 1) | tostring)] | unique | to_entries |
      map({key: ("match" + .value), value: ((101 + .key) | tostring)}) | from_entries
    end
  else {} end;
def expand_update_template($sample):
  reduce ($sample | keys_unsorted | sort_by(-length)[]) as $key
    (.; split("$" + $key) | join($sample[$key]));
def decode_hash_basename:
  # Scoop applies HttpUtility.UrlDecode to the remote filename.
  gsub("\\+"; " ") | decode_percent;
def hash_url_substitutions:
  . as $url |
  (split("#")[0] // "") as $origin |
  (($origin | sub("/+\\z"; "") | split("/") | last) // "") as $leaf |
  ([$leaf | capture(".*[?=]+(?<name>[\\w._-]+)") | .name][0] // $leaf) |
  (if (contains(".") | not) or test("\\A[v.0-9]+\\z"; "i") then
    ($origin | (split("?")[0] // "") | sub("/+\\z"; "") | split("/") | last) // ""
   else . end) |
  (if (contains(".") | not) and ($origin != $url) then
    $url | (split("#")[1] // "") | gsub("\\A/+|/+\\z"; "")
   else . end | decode_hash_basename) as $basename |
  {
    url: $origin,
    baseurl: ($leaf | gsub("(?<meta>[][\\\\.^$*+?(){}|])"; "\\" + .meta) as $literal |
      $origin | gsub($literal; ""; "i") | sub("/+\\z"; "")),
    basename: $basename,
    urlNoExt: ($origin | sub("\\.[^.]*\\z"; "")),
    basenameNoExt: ($basename | sub("\\.[^.]*\\z"; ""))
  };
def check_effective_update_hash($urls; $hash; $captures; $current; $where):
  ([$urls | download_urls | strings] as $download_templates |
   ($hash.url | is_nonempty_str) as $needs_substitutions |
   if ($download_templates | length) <= max_url_count and
      all($download_templates[]; length <= max_url_length) and
      ((($hash.url | type) != "string") or (($hash.url | length) <= max_url_length)) and
      ($download_templates != [] or $needs_substitutions) then
     [($captures + update_samples($current)) as $sample |
       (if $download_templates == [] then null
        else $download_templates[] | expand_update_template($sample) end) as $download |
       (if $needs_substitutions then
         $sample + ($download | if . == null then {} else hash_url_substitutions end)
       else {} end) as $substitutions |
       ($hash.url | if is_nonempty_str then
         expand_update_template($substitutions)
       else "" end) as $checksum |
       (if ($hash.url | is_nonempty_str) and
           ($checksum | (is_https_url | not) or has_unresolved_placeholder or (test("/SHA256SUMS\\z") | not)) then
         "\($where).url must be an https:// URL ending in /SHA256SUMS after expansion with no unresolved placeholders"
       elif ($hash.url | is_nonempty_str) and ($checksum | test("[?#]")) then
         # A query or fragment can make any fetched file look like /SHA256SUMS.
         "\($where).url must not contain a query or fragment: \($checksum | display)"
       elif ($hash.url | is_nonempty_str) and ($checksum | contains($sample.version) | not) then
         # A version-independent checksum file (e.g. /latest/) cannot cover pinned-version installs.
         "\($where).url must reference the release version after expansion: \($checksum | display)"
       elif ($hash.url | is_nonempty_str) and ($checksum | is_approved_busbar_download_url | not) then
         "\($where).url must use an approved Busbar download host (getbusbar.com or github.com/GetBusbar): \($checksum | display)"
       else empty end),
       # Scoop's automatic host rules run after mode selection when the checksum URL is empty;
       # any download without a SHA256SUMS URL would fall back to TOFU hashing.
       (if $download != null and $checksum == "" then
         if ($download | test("https://github\\.com/[^/]+/[^/]+/releases/download/[^/]+/[^/]+"; "i")) then
           "\($where) automatically selects GitHub hashing; set a SHA256SUMS hash URL to guarantee SHA-256"
         elif ($download | test("(?:downloads\\.)?sourceforge.net/projects?/[^/]+/(?:files/)?"; "i")) then
           "\($where) automatically selects SourceForge SHA-1 hashing, but SHA-256 is required"
         elif ($download | test("fosshub.com/.*(?:/|\\?dwl=)"; "i")) then
           "\($where) automatically selects FossHub hashing; set a SHA256SUMS hash URL to guarantee SHA-256"
         else
           "\($where) requires a SHA256SUMS hash URL"
         end
       else empty end)]
   else [] end) | unique[];
def check_update_capture_references($captures; $where):
  ($captures + {matchHead: "", matchTail: ""} | keys_unsorted) as $known |
  ([.. | strings | scan("\\$(match[A-Za-z0-9_]*)") | .[0]] | unique[]) as $key |
  select(any($known[]; . as $prefix | $key | startswith($prefix)) | not) |
  "unresolved autoupdate placeholder $\($key | .[:120]) under \($where)";
def check_direct_update_filenames($urls; $expanded; $current_url; $bin; $scope):
  [$bin | bin_targets | ascii_downcase] as $targets |
  [$expanded[] | download_filename | select(extractable_filename | not)] as $direct |
  ( # Even with an archive present, preserve bin targets supplied by a direct download.
    ($current_url | download_urls | strings | select(is_https_url) | download_filename | select(extractable_filename | not)) as $name |
    select(($targets | index($name) != null) and ($direct | index($name) == null)) |
    "bin target does not match a download destination filename\($scope): \($name | display)"
  ),
  ( # Expansion samples cannot prove that a variable filename will remain fixed.
    range(0; $urls | length) as $i |
    ($expanded[$i] | download_filename) as $name |
    select($name | extractable_filename | not) |
    select(($name | test("\\.(exe|cmd|ps1)\\z")) or ($targets | index($name) != null)) |
    (if ($targets | length > 0 and index($name) == null) then
      "direct download destination filename\($scope) must match a bin target: \($name | display)"
    else empty end),
    ($urls[$i] | download_filename | select(. != $name) |
      "direct download destination filename\($scope) must be invariant: \(. | display)")
  );
def check_update_downloads($url; $current_url; $bin; $extract_dir; $captures; $current; $where; $check_urls):
  [$url | download_urls] as $urls |
  select(($urls | length) <= max_url_count and all($urls[]; is_https_url and length <= max_url_length)) |
  " under \($where)" as $scope |
  [($captures + update_samples($current)) as $sample | ($urls | map(expand_update_template($sample))) as $expanded |
    (if $check_urls then
      ($urls[] | strings | select(is_https_url) | url_embedded_versions("")[] |
        "url\($scope) contains hardcoded version \(. | display)"),
      ($expanded[] | select(has_unresolved_placeholder) |
        "url\($scope) contains an unresolved placeholder after expansion: \(. | display)"),
      check_url($expanded; $scope),
      ($expanded | check_cache_filename($sample.version; $scope)),
      check_url_version($urls | map(gsub("\\$version(?=[A-Za-z])"; "VERSION") | expand_update_template($sample)); $sample.version; $scope)
     else empty end),
    check_download_contents($expanded; $bin; $extract_dir; $scope),
    check_direct_update_filenames($urls; $expanded; $current_url; $bin; $scope)
  ] | unique[];
def has_custom_checkver_capture($captures):
  . as $template |
  any($captures | keys_unsorted[]; . as $key | $template | contains("$" + $key)) or
  test("\\$match(?!Head|Tail)");
def check_update_fields($where; $target; $root; $root_update; $captures; $current):
  ($target.url) as $manifest_url |
  ([.url, .extract_dir, .hash] | check_update_capture_references($captures; $where)),
  (if has("url") then
    check_url(.url; " under \($where)"),
    check_update_downloads(.url; $manifest_url // $root.url; $target.bin // $root.bin;
      $root_update.extract_dir // .extract_dir // $target.extract_dir // $root.extract_dir; $captures; $current; $where; true),
    (.url | if type == "array" then .[] else . end |
      select(is_https_url and ((split("#")[0] | contains("$version")) | not)) |
      "url under \($where) must contain the $version placeholder"),
    (if (($file | split("/") | last) == "busbar.json") then
      (.url | download_urls | strings | select(has_custom_checkver_capture($captures)) |
        "url under \($where) must not depend on custom checkver captures (breaks pinned-version installs): \(. | display)")
     else empty end),
    (if ($manifest_url | type == "string" or type == "array") and
        (.url | type == "string" or type == "array") and
        (.url | download_count) != ($manifest_url | download_count) then
      "autoupdate url count does not match manifest url count under \($where)"
    else empty end)
  else empty end),
  check_extract_field(.; "extract_dir"; " under \($where)"; "\\A[A-Za-z0-9._$-]+\\z"),
  (.extract_dir | download_urls | strings | select(contains("$")) | . as $template |
    (if has_custom_checkver_capture($captures) then
      "custom checkver captures are not allowed in extract_dir under \($where): \(. | display)"
    else
      [update_samples($current) as $sample | $template | expand_update_template($sample)] | unique[] |
      select(bad_strict_rel_path) |
      "unsafe path in extract_dir under \($where) after expansion: \(. | display)"
    end)),
  (if has("extract_dir") and ($target | has("extract_dir") | not) then
    "extract_dir under \($where) requires extract_dir at the corresponding manifest scope"
  elif has("extract_dir") and
      ($target.extract_dir | type == "string" or type == "array") and
      (.extract_dir | type == "string" or type == "array") and
      (.extract_dir | download_count) != ($target.extract_dir | download_count) then
    "autoupdate extract_dir count does not match manifest extract_dir count under \($where)"
  else empty end),
  (if (($file | split("/") | last) == "busbar.json") then
    (.hash? | objects | .url | strings | select(has_custom_checkver_capture($captures)) |
      "\($where).hash.url must not depend on custom checkver captures (breaks pinned-version installs): \(. | display)")
   else empty end),
  (if has("hash") then .hash | check_update_hash("\($where).hash") else empty end);
def check_autoupdate:
  if has("autoupdate") then
    . as $manifest |
    (.checkver | update_capture_samples) as $captures |
    .autoupdate | . as $update |
    if type != "object" then "autoupdate must be an object"
    else
      # Scoop adds custom keys to a case-insensitive substitution table.
      ([first(update_samples(null)) | keys_unsorted[] | ascii_downcase] as $builtins |
        $captures | keys_unsorted[] | . as $key |
        select($builtins | index($key | ascii_downcase) != null) |
        "checkver capture collides with built-in autoupdate substitution $\($key)"),
      unknown_fields(["url", "hash", "extract_dir", "architecture"]; "autoupdate"),
      check_update_fields("autoupdate"; $manifest; {}; {}; $captures; $manifest.version),
      (if ($manifest | has("hash")) then
        check_effective_update_hash($update.url; (($update.hash | objects) // {}); $captures; $manifest.version; "autoupdate.hash")
      else
        $manifest.architecture | objects | to_entries[] | select(.key | valid_arch) |
        .key as $arch |
        (($update.architecture | objects | .[$arch] | objects) // {}) as $arch_update |
        ($arch_update.hash // $update.hash) as $hash |
        (if $arch_update | has("hash") then "autoupdate.architecture.\($arch).hash" else "autoupdate.hash" end) as $where |
        check_effective_update_hash($arch_update.url // $update.url; (($hash | objects) // {}); $captures; $manifest.version; $where),
        (if ($arch_update | has("hash")) and ($update | has("hash")) and (($update.hash | type) == "object") then
          check_effective_update_hash($arch_update.url // $update.url; $update.hash; $captures; $manifest.version; "autoupdate.hash")
         else empty end)
      end),
      (select(has("url")) |
        $manifest.architecture | objects | to_entries[] | select(.key | valid_arch) |
        .key as $arch | .value | objects |
        check_update_downloads($update.url; .url // $manifest.url; .bin // $manifest.bin;
          $update.extract_dir // (($update.architecture | objects)[$arch] | objects | .extract_dir) // .extract_dir // $manifest.extract_dir;
          $captures; $manifest.version; "autoupdate.architecture.\($arch)"; false)),
      (if has("extract_dir") and any($manifest.architecture | objects | .[] | objects; has("extract_dir")) then
        "extract_dir under autoupdate conflicts with a manifest architecture extract_dir override"
       else empty end),
      (if ($manifest | has("url")) and any($manifest.architecture | objects | .[] | objects; .url != null) then
        "autoupdate cannot mix root and architecture download URLs"
       else empty end),
      (if ($manifest | has("url")) and any($manifest.architecture | objects | .[] | objects; .hash != null) then
        "autoupdate cannot mix a root download URL and architecture hashes"
       else empty end),
      (if ($manifest | has("url") or has("hash")) and (has("url") | not) then
        "missing root url under autoupdate"
       else empty end),
      ($manifest.architecture | objects | to_entries[] | select(.key | valid_arch) |
        select(.value | type == "object" and .url != null) |
        .key as $arch |
        select(([$update.architecture | objects | .[$arch] | objects | select(has("url"))] | length) == 0) |
        "missing url under autoupdate.architecture.\($arch)"),
      (if has("architecture") then
        .architecture |
        if type != "object" or length == 0 then "autoupdate.architecture must be a non-empty object"
        else
          to_entries[] | .key as $arch | ("autoupdate.architecture." + ($arch[:120] | gsub("[^A-Za-z0-9_-]"; "?"))) as $where |
          (($manifest.architecture | objects) // {}) as $manifest_arches |
          (($manifest_arches[$arch] | objects) // {}) as $target |
          if ($arch | valid_arch | not) then
            "unsupported autoupdate architecture: \($arch | display)"
          else
            (if ($manifest_arches | has($arch) | not) then "\($where) requires a corresponding manifest architecture" else empty end),
            (.value |
              if type != "object" then "\($where) must be an object"
              else
                unknown_fields(["url", "hash", "extract_dir"]; $where),
                (if ($manifest | has("hash")) and has("hash") then
                  "hash under \($where) is ignored when the manifest has a root hash"
                 else empty end),
                (if ($update | has("extract_dir")) and has("extract_dir") then
                  "extract_dir under \($where) is ignored when autoupdate has a root extract_dir"
                 else empty end),
                (if ($manifest | has("url")) and has("url") then
                  "url under \($where) is ignored when the manifest has a root url"
                 else empty end),
                (if has("url") and $target.url == null then
                  "url under \($where) requires a corresponding manifest architecture url"
                 else empty end),
                (if has("url") or
                    $target.url != null or
                    ($manifest_arches[$arch] != null and $manifest.url != null) then empty
                 else "missing url under \($where)" end),
                check_update_fields($where; $target; $manifest; $update; $captures; $manifest.version)
              end)
          end
        end
      else empty end)
    end
  else empty end;

def check_architecture:
  . as $root |
  (if has("url") or has("hash") then check_url_hash_pair(.; ""; .version) else empty end),
  (.architecture |
    if type != "object" or length == 0 then "architecture must be a non-empty object"
    else
      (if has("64bit") or ($root | has("url") and has("hash")) then empty
       else "missing effective 64bit download" end),
      (if has("64bit") or ($root | has("bin")) then empty
       else "missing bin under architecture.64bit" end),
      (to_entries[] | .key as $arch |
        if ($arch | valid_arch | not) then "unsupported architecture: \($arch | display)"
        else
          .value | (" under architecture." + $arch) as $where |
          if type != "object" then "architecture.\($arch) must be an object"
          else
            unknown_fields(["url", "hash", "bin", "extract_dir"]; "architecture." + $arch),
            (if has("url") and .url == null then "url\($where) must not be null" else empty end),
            (if has("hash") and .hash == null then "hash\($where) must not be null" else empty end),
            (if .url != null and .hash == null and ($root | has("url")) and $root.url != null and ([.url | download_urls] != [$root.url | download_urls]) then
               "missing hash\($where): architecture url overrides root url and cannot inherit root hash"
             else empty end),
            (if .hash != null and .url == null and ($root | has("hash")) and $root.hash != null and ([.hash | download_urls] != [$root.hash | download_urls]) then
               "missing url\($where): architecture hash overrides root hash without overriding root url"
             else empty end),
            (if has("url") then
               if .url != null and .url != "" then
                 check_url(.url; $where),
                 (.url | check_cache_filename($root.version; $where))
               elif .url == "" then "missing url\($where)"
               else empty end
             elif ($root | has("url")) and ($root.url != null) and ($root.url != "") then empty
             else "missing url\($where)" end),
            (if has("hash") then
               if .hash != null and .hash != "" then check_hash(.hash; $where)
               elif .hash == "" then "missing hash\($where)"
               else empty end
             elif ($root | has("hash")) and ($root.hash != null) and ($root.hash != "") then empty
             else "missing hash\($where)" end),
            ((if has("url") then .url else $root.url end) as $eff_url |
             (if has("hash") then .hash else $root.hash end) as $eff_hash |
             if ((($eff_url | type) == "string") or (($eff_url | type) == "array"))
                and ((($eff_hash | type) == "string") or (($eff_hash | type) == "array"))
                and (($eff_url | download_count) != ($eff_hash | download_count)) then
               "url and hash counts do not match\($where)"
             else empty end),
            check_extract_field(.; "extract_dir"; $where; "\\A[A-Za-z0-9._-]+\\z"),
            check_download_contents(.url // $root.url; .bin // $root.bin;
                                    .extract_dir // $root.extract_dir; $where),
            check_url_version(.url // $root.url; $root.version; $where),
            (if has("bin") then
               check_bin(.bin; $where)
             elif ($root | has("bin") | not) then "missing bin\($where)"
             else empty end)
          end
        end)
    end);

def decode_unreserved:
  gsub("(?<esc>%[0-9a-fA-F]{2})";
    (.esc | ascii_upcase) as $u |
    if $u | test("\\A%(?:3[0-9]|4[1-9A-F]|5[0-9A]|6[1-9A-F]|7[0-9A]|2D|2E|5F|7E)\\z") then
      $u | decode_percent
    else $u end);

def canonical_download_url:
  (split("#")[0] // "") as $u |
  $u |
  (try (capture("\\A(?<scheme>[Hh][Tt][Tt][Pp][Ss])://(?<host>[^/:?]+)(?::(?<port>[0-9]+))?(?<rest>.*)\\z") |
    (.port | if . == null then null else sub("\\A0+"; "") | if . == "" then "0" else . end end) as $port |
    "\(.scheme | ascii_downcase)://\(.host | ascii_downcase)\(if $port == null or $port == "443" then "" else ":" + $port end)\(.rest | split("?") | ((.[0] // "") | decode_unreserved) + (if length > 1 then "?" + (.[1:] | join("?")) else "" end))")
   catch $u);

def check_conflicting_url_hashes:
  . as $root |
  [
    (if has("url") and has("hash") then
       {u: [.url | download_urls], h: [.hash | download_urls]}
     else empty end),
    (select(.architecture | type == "object") | .architecture |
       to_entries[] | select((.key | valid_arch) and (.value | type == "object")) | .value |
       {u: [(if .url == null then $root.url else .url end) | download_urls],
        h: [(if .hash == null then $root.hash else .hash end) | download_urls]})
    | select((.u | length) == (.h | length) and (.u | length) <= max_url_count)
    | range(0; .u | length) as $i
    | select((.u[$i] | is_https_url) and (.u[$i] | length <= max_url_length) and (.h[$i] | is_sha256))
    | {url: (.u[$i] | canonical_download_url), hash: .h[$i]}
  ] | group_by(.url)[] | select(([.[].hash] | unique | length) > 1) |
    "conflicting sha256 hashes for download url: \(.[0].url | display)";

# The three engine packages never share an executable or an archive.
# Check both the install and the pinned-version update path against the
# canonical busbar-release asset contract (including raw Windows desktop Lite
# and standalone busbar-migrate tool releases).
def check_release_package:
  ($file | split("/") | last | rtrimstr(".json")) as $name |
  select($name == "busbar-lite" or $name == "busbar-migrate" or
         ($name == "busbar" and $ARGS.named.release == "1")) |
  "https://getbusbar.com/download/busbar" as $engine_base |
  "https://getbusbar.com/download/busbar-migrate" as $migrate_base |
  (.architecture | (objects | .["64bit"] | objects | .hash) // null) as $digest |
  (if (.version | type != "string") or (.version | test("\\A(0|[1-9][0-9]*)(\\.(0|[1-9][0-9]*)){2}\\z") | not) then
     "expected a stable release version"
   elif (.version | test("\\A(?:0\\.|1\\.[0-5]\\.)")) then
     "Busbar packages require 1.6.0 or later" else empty end),
  (if $name == "busbar-lite" then
     "busbar-x86_64-pc-windows-msvc-lite.exe" as $asset |
     (if .bin != [[$asset, "busbar-lite"]] or has("extract_dir") or has("url") or has("hash") or
         .architecture != {"64bit": {url: "\($engine_base)/v\(.version)/\($asset)", hash: $digest}} or
         ($digest | is_sha256 | not) then
        "expected busbar-lite.exe shim for busbar-x86_64-pc-windows-msvc-lite.exe" else empty end),
     (if .checkver != {url: "\($engine_base)/latest.json", jsonpath: "$.version"} or
         .autoupdate != {architecture: {"64bit": {url: "\($engine_base)/v$version/\($asset)"}},
                         hash: {url: "\($engine_base)/v$version/SHA256SUMS"}} then
        "expected \($name) update URL and matching versioned SHA256SUMS" else empty end)
   elif $name == "busbar-migrate" then
     "busbar-migrate-\(.version)-x86_64-pc-windows-msvc.zip" as $asset |
     "busbar-migrate-$version-x86_64-pc-windows-msvc.zip" as $update_asset |
     (if .bin != "busbar-migrate.exe" or has("extract_dir") or has("url") or has("hash") or
         .architecture != {"64bit": {url: "\($migrate_base)/v\(.version)/\($asset)", hash: $digest}} or
         ($digest | is_sha256 | not) then
        "expected busbar-migrate.exe and its exact Windows x86_64 release ZIP" else empty end),
     (if .checkver != {url: "\($migrate_base)/latest.json", jsonpath: "$.version"} or
         .autoupdate != {architecture: {"64bit": {url: "\($migrate_base)/v$version/\($update_asset)"}},
                         hash: {url: "\($migrate_base)/v$version/SHA256SUMS"}} then
        "expected \($name) update URL and matching versioned SHA256SUMS" else empty end)
   else
     "busbar-x86_64-pc-windows-msvc.zip" as $asset |
     (if .bin != "busbar.exe" or has("extract_dir") or has("url") or has("hash") or
         .architecture != {"64bit": {url: "\($engine_base)/v\(.version)/\($asset)", hash: $digest}} or
         ($digest | is_sha256 | not) then
        "expected busbar.exe and its exact Windows x86_64 release ZIP" else empty end),
     (if .checkver != {url: "\($engine_base)/latest.json", jsonpath: "$.version"} or
         .autoupdate != {architecture: {"64bit": {url: "\($engine_base)/v$version/\($asset)"}},
                         hash: {url: "\($engine_base)/v$version/SHA256SUMS"}} then
        "expected \($name) update URL and matching versioned SHA256SUMS" else empty end)
   end);

def check_manifest:
  check_release_package,
  unknown_fields(["version", "description", "homepage", "license", "url", "hash", "bin",
                  "extract_dir", "architecture", "checkver", "autoupdate", "notes"]; "manifest"),
  (if .version == null or .version == "" then "missing version"
   elif (.version | is_semver | not) then "version must be valid semver: \(.version | display)"
   else empty end),
  (if .description == null or .description == "" then "missing description"
   elif (.description | is_nonempty_str | not) then "description must be a non-empty string"
   elif (.description | has_terminal_controls) then "description contains disallowed control characters"
   else empty end),
  (if .homepage == null or .homepage == "" then "missing homepage"
   elif (.homepage | is_https_url | not) then "homepage must be an https:// URL: \(.homepage | display)"
   else empty end),
  check_license,
  check_extract_field(.; "extract_dir"; ""; "\\A[A-Za-z0-9._-]+\\z"),
  (if has("notes") then
    .notes |
    if type == "string" then
      if has_terminal_controls then "notes contains disallowed control characters" else empty end
    elif type == "array" then
      if length == 0 then "notes array must not be empty"
      elif all(.[]; type == "string") | not then "notes must be a string or array of strings"
      elif any(.[]; has_terminal_controls) then "notes contains disallowed control characters"
      else empty end
    else "notes must be a string or array of strings" end
  else empty end),
  check_checkver,
  check_autoupdate,
  (if has("bin") then check_bin(.bin; "") else empty end),
  check_conflicting_url_hashes,
  (if has("architecture") then
     check_architecture,
     (select(.architecture | objects | has("32bit") and has("64bit") and has("arm64") | not) |
       check_download_contents(.url; .bin; .extract_dir; " (top-level defaults)"),
       check_url_version(.url; .version; " (top-level defaults)"),
       (if (.url != null or .hash != null) and (has("bin") | not) then
          "missing bin (top-level defaults)"
        else empty end))
   else
     check_url_hash_pair(.; " (top level, no architecture block)"; .version),
     check_download_contents(.url; .bin; .extract_dir; " (top level, no architecture block)"),
     check_url_version(.url; .version; " (top level, no architecture block)"),
     (if has("bin") then empty else "missing bin" end)
   end);

def problems:
  if length == 0 then "empty manifest file"
  elif length > 1 then "manifest must contain exactly one JSON object"
  elif (.[0] | type) != "object" then "manifest root must be a JSON object"
  else .[0] | check_manifest end;

(try reduce problems as $problem ({count: 0, lines: []};
  .count += 1 | if .count <= 50 then .lines += [$problem] else . end)
 catch ("" | halt_error(6))) |
($file | display_path) as $path |
if .count == 0 then "ok: \($path)"
else
  (.lines[] | "\($path): \(.)"),
  (if .count > 50 then "\($path): ... (\(.count - 50) additional errors omitted)" else empty end),
  ("" | halt_error(1))
end
