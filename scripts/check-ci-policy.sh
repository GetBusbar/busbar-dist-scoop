#!/bin/sh
# Check the repository's CI YAML conventions. Policy-bearing mappings must
# use block form. Tag sequences may use flow form, block form, or anchors.
set -eu
require_tags=
while [ "$#" -gt 0 ]; do
  case $1 in
    --require-tag|--require-tag=*)
      if [ "$1" = --require-tag ]; then
        [ "$#" -ge 2 ] || { echo "check-ci-policy: --require-tag requires <job>=<tag>" >&2; exit 2; }
        shift
        spec=$1
      else
        spec=${1#--require-tag=}
      fi
      case $spec in
        *'
'*|=*|*=|*'='*'='*) echo "check-ci-policy: invalid --require-tag specification" >&2; exit 2 ;;
        ?*=?*) ;;
        *) echo "check-ci-policy: --require-tag requires <job>=<tag>" >&2; exit 2 ;;
      esac
      require_tags=${require_tags:+$require_tags
}$spec
      shift ;;
    --) shift; break ;;
    -*) echo "check-ci-policy: unknown option: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
if [ "$#" -gt 1 ] || [ -z "${1-.gitlab-ci.yml}" ]; then
  echo "check-ci-policy: expected at most one nonempty CI file argument" >&2
  exit 2
fi
file=${1-.gitlab-ci.yml}
case $file in /*) ;; *) file=./$file ;; esac
REQ_TAGS="$require_tags" LC_ALL=C awk '
  function trim(s) {
    sub(/^[[:space:]]+/, "", s)
    sub(/[[:space:]]+$/, "", s)
    return s
  }
  function unquote(s, q) {
    q = substr(s, 1, 1)
    if ((q == sq || q == dq) && substr(s, length(s), 1) == q)
      return substr(s, 2, length(s) - 2)
    return s
  }
  function quote_escape(q, c, after) {
    return (q == dq && c == "\\") || (q == sq && c == sq && after == sq)
  }
  function uncomment(s, q,    i, c, before, after, boundary, closed_quote, closed_flow) {
    boundary = (q == "") ? 1 : 0
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      before = (i > 1) ? substr(s, i - 1, 1) : ""
      after = substr(s, i + 1, 1)
      if (q) {
        if (quote_escape(q, c, after)) i++
        else if (c == q) {
          q = ""
          closed_quote = i
          boundary = 0
        }
      } else if (c == "#" && (i == 1 || before ~ /[[:space:]]/ || closed_flow == i - 1)) {
        return trim(substr(s, 1, i - 1))
      } else if (c ~ /[[:space:]]/) {
        continue
      } else if (boundary && (c == sq || c == dq)) {
        q = c
        boundary = 0
      } else if (boundary && c == "!" &&
                 match(substr(s, i), /^(!<[^>]+>|![^[:space:],{}\[\]]*)/)) {
        i += RLENGTH - 1
      } else if (boundary && c == "&" &&
                 after != "" && after !~ /[[:space:],{}\[\]]/) {
        if (match(substr(s, i + 1), /[[:space:],{}\[\]]/)) i += RSTART - 1
        else break
      } else if (c == "{" || c == "[" || c == ",") {
        boundary = 1
      } else if (c == "}" || c == "]") {
        closed_flow = i
        boundary = 0
      } else if (c == ":" && (after == "" || after ~ /[[:space:],{}\[\]]/ || closed_quote == i - 1)) {
        boundary = 1
      } else if (!(boundary && (c == "-" || c == "?") && (after == "" || after ~ /[[:space:]]/))) {
        boundary = 0
      }
    }
    return trim(s)
  }
  function compact(s,    i, c, delimiter, out) {
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (delimiter || c !~ /[[:space:]]/) out = out c
      if (delimiter && c == "\\") out = out substr(s, ++i, 1)
      else if (c == delimiter) delimiter = ""
      else if (!delimiter && (c == dq || c == "/")) delimiter = c
    }
    return out
  }
  function check_flow_keys(s,    i, c) {
    # Retain flow collection and quote state across physical lines.
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (!flow_quote && flow_key_start[flow_depth] && c !~ /[[:space:]]/) {
        flow_key_start[flow_depth] = 0
        if (flow_map[flow_depth] && substr(s, i) ~ /^([!&*]|\?([[:space:],{}\[\]]|$))/)
          report(NR, "YAML mapping keys must not use tags, anchors, or explicit key syntax")
        if (flow_map[flow_depth] &&
            substr(s, i) ~ /^((timeout|tags|retry|<<)[[:space:]]*:([[:space:],{}\[\]]|$)|("(timeout|tags|retry|<<)"|\047(timeout|tags|retry|<<)\047)[[:space:]]*:)/)
          flow_policy_key = 1
        if (substr(s, i) ~ /^(BUSBAR_POOL_SUFFIX[[:space:]]*:([[:space:],{}\[\]]|$)|("BUSBAR_POOL_SUFFIX"|\047BUSBAR_POOL_SUFFIX\047)[[:space:]]*:)/)
          report(NR, "BUSBAR_POOL_SUFFIX is retired and forbidden")
      }
      if (c == "\\" && flow_key[flow_depth])
        report(NR, "escaped YAML keys are unsupported")
      if (flow_quote) {
        if (flow_quote == dq && c == "\\") i++
        else if (flow_quote == sq && c == sq && substr(s, i + 1, 1) == sq) i++
        else if (c == flow_quote) flow_quote = ""
      } else if (c ~ /[[:space:]]/) {
        continue
      } else if (flow_node_start[flow_depth] && (c == sq || c == dq)) {
        flow_quote = c
        flow_node_start[flow_depth] = 0
      } else if (flow_node_start[flow_depth] && c == "!" &&
                 match(substr(s, i), /^(!<[^>]+>|![^[:space:],{}\[\]]*)/)) {
        i += RLENGTH - 1
      } else if (flow_node_start[flow_depth] && c == "&" &&
                 substr(s, i + 1, 1) != "" && substr(s, i + 1, 1) !~ /[[:space:],{}\[\]]/) {
        if (match(substr(s, i + 1), /[[:space:],{}\[\]]/)) i += RSTART - 1
        else break
      } else if (c == "{" || c == "[") {
        if (flow_depth == 0) flow_open_line = NR
        if (flow_depth > 0) flow_node_start[flow_depth] = 0
        flow_map[++flow_depth] = (c == "{")
        flow_key_start[flow_depth] = 1
        flow_key[flow_depth] = flow_map[flow_depth]
        flow_node_start[flow_depth] = 1
      } else if (c == "}" || c == "]") {
        if (--flow_depth == 0) return
        flow_node_start[flow_depth] = 0
      } else if (c == ",") {
        flow_key_start[flow_depth] = 1
        flow_key[flow_depth] = flow_map[flow_depth]
        flow_node_start[flow_depth] = 1
      } else if (c == ":" && (substr(s, i + 1, 1) ~ /[[:space:],{}\[\]]/ ||
                             substr(s, i + 1, 1) == "" || substr(s, i - 1, 1) == dq ||
                             substr(s, i - 1, 1) == sq)) {
        flow_key[flow_depth] = 0
        flow_node_start[flow_depth] = 1
      } else {
        flow_node_start[flow_depth] = 0
      }
    }
  }
  function strip_properties(s) {
    while (sub(/^[&!][^[:space:]]*([[:space:]]+|$)/, "", s)) continue
    return s
  }
  function check_aliases(s, line,    name) {
    # Variables and matrices may use any key, so their contents are unchecked.
    while (match(s, /\*[^[:space:],{}\[\]]+/)) {
      name = substr(s, RSTART + 1, RLENGTH - 1)
      if (name in unchecked_anchor)
        report(line, "aliases must not reuse unchecked mappings as CI policy fields")
      s = substr(s, RSTART + RLENGTH)
    }
  }
  function check_merge(s, line) {
    # Flow merge values may only list aliases. This also rejects the
    # single-pair form, as in [retry: 2].
    if (!merge_unchecked) check_aliases(s, line)
    gsub(/\*[^[:space:],{}\[\]]+/, "", s)
    if (s !~ /^[[:space:],\[\]]*$/)
      report(line, "CI policy fields must use block mappings")
  }
  function check_merge_line(s, column,    dash) {
    # Follow a merge value that starts on a line after its key.
    dash = (s ~ /^-([[:space:]]|$)/)
    if (column < merge_indent || (column == merge_indent && !dash)) {
      merge_open = 0
      return
    }
    if (dash && (merge_node || column == merge_sequence)) {
      if (merge_sequence < 0) merge_sequence = column
      sub(/^-[[:space:]]*/, "", s)
      merge_node = 1
    }
    if (!merge_node) return
    s = strip_properties(s)
    if (s == "") return
    merge_node = 0
    if (s ~ /^[*{\[]/) {
      check_merge(s, NR)
      merge_flow = flow_depth
    }
  }
  function report(line, message) {
    print FILENAME ":" line ": " message
    failed = 1
  }
  function finish_job() {
    if (job_line && !job_timeout)
      report(job_line, "job must declare an explicit timeout of at least 3h")
    if (job_line && !job_tags)
      report(job_line, "job must declare an explicit non-empty tags list")
    job_name = ""
    job_line = job_indent = job_timeout = job_tags = job_key_seen = 0
  }
  function anchor_name(s) {
    return substr(s, 2, match(s " ", /[[:space:]]/) - 2)
  }
  function count_anchors(s,    i, c, after, before, boundary, count, end, closed_quote) {
    boundary = anchor_flow ? anchor_boundary : 1
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      after = substr(s, i + 1, 1)
      before = substr(s, i - 1, 1)
      if (anchor_quote) {
        if (quote_escape(anchor_quote, c, after)) i++
        else if (c == anchor_quote) {
          anchor_quote = ""
          closed_quote = i
          boundary = 0
        }
      } else if (c == "#" && (i == 1 || before ~ /[[:space:]]/)) break
      else if (c ~ /[[:space:]]/) continue
      else if (boundary && (c == sq || c == dq)) {
        anchor_quote = c
        anchor_quote_line = NR
      }
      else if (boundary && c == "!" &&
               match(substr(s, i), /^(!<[^>]+>|![^[:space:],{}\[\]]*)/)) {
        i += RLENGTH - 1
      }
      else if (boundary && c == "&" &&
               after != "" && after !~ /[[:space:],{}\[\]]/) {
        count++
        boundary = 1
        end = match(substr(s, i + 1), /[[:space:],{}\[\]]/)
        if (!end) break
        i += end - 1
      } else if (boundary && c ~ /[\[{]/) {
        anchor_flow++
      } else if (anchor_flow && c ~ /[\]}]/) {
        anchor_flow--
        boundary = 0
      } else if (anchor_flow && c == ",") boundary = 1
      else if (c == ":" && (after == "" || after ~ /[[:space:]]/ ||
                            (anchor_flow && (after ~ /[,{}\[\]]/ || closed_quote == i - 1)))) boundary = 1
      else if (!(boundary && c ~ /[-?]/ && after ~ /[[:space:]]/)) boundary = 0
    }
    anchor_boundary = boundary
    return count
  }
  function continue_block_quote(s,    i, c, tail) {
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (quote_escape(anchor_quote, c, substr(s, i + 1, 1))) i++
      else if (c == anchor_quote) {
        anchor_quote = ""
        tail = substr(s, i + 1)
        if (tail !~ /^([[:space:]]+#.*|[[:space:]]*)$/)
          report(NR, "unexpected content after multiline quoted YAML scalar")
        return
      }
    }
  }
  function track_scalar(s, column) {
    # Record the parent indentation of the last block node. Once that node has
    # content, more deeply indented lines can only continue it.
    scalar_open = column > scalar_indent
    while (match(s, /^-([[:space:]]+|$)/)) {
      scalar_indent = column
      scalar_open = 1
      column += RLENGTH
      s = substr(s, RLENGTH + 1)
    }
    if (match(s, /^("([^"\\]|\\.)*"|\047([^\047]|\047\047)*\047)[[:space:]]*:([[:space:]]|$)/) ||
        match(s, /:([[:space:]]|$)/)) {
      scalar_indent = column
      scalar_open = 1
      s = trim(substr(s, RSTART + RLENGTH))
    }
    while (sub(/^[&!][^[:space:]]*([[:space:]]+|$)/, "", s)) continue
    if (s == "") scalar_open = 0
  }
  function check_anchors(line) {
    if (anchors > tracked_anchor)
      report(line, "YAML anchors are unsupported in this position")
    anchors = tracked_anchor = 0
  }
  function track_anchor(name) {
    if (!inside_flow) tracked_anchor = 1
    if (defined_anchor[name]++) {
      report(NR, "duplicate YAML anchor &" name)
      exit 1
    }
  }
  function check_tag(s, line,    name) {
    s = trim(s)
    if (s ~ /^\*[A-Za-z0-9_.-]+$/) {
      name = substr(s, 2)
      if (!(name in scalar) || scalar[name] ~ /^\*/) {
        report(line, "unresolved runner tag alias " s)
        return
      }
      s = scalar[name]
    }
    if (s == unquote(s) && (tolower(s) ~ /^(true|false|null|~|yes|no|on|off|y|n|[+-]?\.inf|\.nan)$/ ||
        s ~ /^[+-]?(0[xX][0-9a-fA-F_]+|0[oO][0-7_]+|0[bB][01_]+|([0-9][0-9_]*(\.[0-9_]*)?|\.[0-9][0-9_]*)([eE][+-]?[0-9][0-9_]*)?)$/)) {
      report(line, "runner tags must be strings")
      return
    }
    s = unquote(s)
    if (tag_list && job_name != "" && tag_indent == job_indent) job_tag_seen[job_name, s] = 1
    if (s ~ /-protected$/)
      report(line, "retired protected runner tag " s)
    else if (s !~ /^[A-Za-z0-9_.-]+$/)
      report(line, "unsupported runner tag syntax")
  }
  function check_list(s, line,    items, count, i, name) {
    s = trim(s)
    if (s ~ /^\*[A-Za-z0-9_.-]+$/) {
      name = substr(s, 2)
      if (!(name in sequence)) {
        report(line, "unresolved runner tags alias " s)
        return
      }
      s = sequence[name]
    }
    if (s !~ /^\[.*\]$/) {
      report(line, "tags must be a runner tag list")
      return
    }
    s = trim(substr(s, 2, length(s) - 2))
    if (s == "") {
      report(line, "runner tag list must be non-empty")
      return
    }
    count = split(s, items, ",")
    if (trim(items[count]) == "") count--
    for (i = 1; i <= count; i++) check_tag(items[i], line)
  }
  function finish_list() {
    if (tag_list) {
      # Block entries have already been checked.
      if (!block_list) check_list(tag_value, tag_line)
      if (tag_anchor != "") sequence[tag_anchor] = saved_tags
    } else if (tag_anchor != "") {
      if (tag_value ~ /^\[/) sequence[tag_anchor] = tag_value
      else if (block_list) sequence[tag_anchor] = saved_tags
      else if (tag_value != "") scalar[tag_anchor] = tag_value
    }
    tag_line = tag_list = flow = block_list = 0
    tag_value = tag_anchor = saved_tags = ""
  }
  function check_retry_reason(s, line) {
    if (unquote(trim(s)) !~ /^(runner_system_failure|scheduler_failure)$/)
      report(line, "retry.when allows only runner_system_failure and scheduler_failure")
  }
  function check_retry_when(s, line,    items, count, i) {
    if (s !~ /^\[.*\]$/) {
      report(line, "retry.when must be a list")
      return
    }
    s = trim(substr(s, 2, length(s) - 2))
    if (s == "") return
    count = split(s, items, ",")
    if (trim(items[count]) == "" && count > 1) count--
    for (i = 1; i <= count; i++) check_retry_reason(items[i], line)
    retry_reasons += count
  }
  function check_retry_field(key, value, line) {
    if (key == "exit_codes") {
      report(line, "retry.exit_codes is forbidden")
    } else if (key == "max") {
      if (retry_max_seen++) report(line, "duplicate retry.max")
      if (value !~ /^[012]$/) report(line, "retry.max must be 0, 1, or 2")
      retry_disabled = (value == "0")
    } else if (key == "when") {
      if (retry_when_seen++) report(line, "duplicate retry.when")
    } else report(line, "unsupported retry mapping key")
  }
  function finish_retry() {
    if (!retry_disabled && !retry_reasons)
      report(retry_line, "enabled retry requires a nonempty allowlisted retry.when list")
    retry_line = retry_disabled = retry_max_seen = retry_when_seen = retry_reasons = retry_field_indent = 0
  }
  function check_retry_mapping(s, line,    key, value) {
    if (s !~ /^\{.*\}$/) {
      report(line, "unsupported retry mapping syntax")
      finish_retry()
      return
    }
    s = trim(substr(s, 2, length(s) - 2))
    while (s != "") {
      if (!match(s, /^("[A-Za-z_]+"|\047[A-Za-z_]+\047|[A-Za-z_]+)[[:space:]]*:/)) {
        report(line, "unsupported retry mapping syntax")
        break
      }
      key = unquote(trim(substr(s, 1, RLENGTH - 1)))
      s = trim(substr(s, RLENGTH + 1))
      if (match(s, /^\[[^\[\]]*\]/)) {
        value = substr(s, 1, RLENGTH)
        s = trim(substr(s, RLENGTH + 1))
      } else {
        value = s
        sub(/,.*/, "", value)
        s = trim(substr(s, length(value) + 1))
      }
      check_retry_field(key, trim(value), line)
      if (key == "when") check_retry_when(trim(value), line)
      if (s == "") break
      if (s !~ /^,/) {
        report(line, "unsupported retry mapping syntax")
        break
      }
      s = trim(substr(s, 2))
    }
    finish_retry()
  }
  BEGIN {
    sq = sprintf("%c", 39)
    dq = sprintf("%c", 34)
    mr = "$CI_PIPELINE_SOURCE==" dq "merge_request_event" dq
    branch = "$CI_COMMIT_BRANCH==$CI_DEFAULT_BRANCH"
    web = "$CI_PIPELINE_SOURCE==" dq "web" dq
    protected = "$CI_COMMIT_REF_PROTECTED==" dq "true" dq "&&("
    mirror_branch = "$CI_COMMIT_BRANCH=~/^(qa|main)$/"
    mirror_refs = mirror_branch "||$CI_COMMIT_TAG=~/^v[0-9]/||"
    reserved = "^(default|workflow|stages|variables|include|image|services|before_script|after_script|cache)$"
  }
  {
    if (NR == 1) sub(/^\357\273\277/, "")
    sub(/\r$/, "")
    if (index($0, "\r")) report(NR, "bare carriage returns are not allowed in CI YAML")
    # YAML 1.1 parsers treat NEL, LS, and PS as line breaks.
    if (index($0, "\302\205") || index($0, "\342\200\250") || index($0, "\342\200\251"))
      report(NR, "non-LF line breaks are not allowed in CI YAML")
    check_anchors(NR - 1)
    indent = match($0, /[^ ]/) - 1
    if (indent < 0) next
    if (anchor_quote && !anchor_flow && !flow_depth) {
      if (tag_line && block_list)
        report(NR, "multiline block-form runner tags are unsupported")
      continue_block_quote($0)
      next
    }
    inside_flow = anchor_flow || flow_depth
    scalar_continuation = !inside_flow && scalar_open && indent > scalar_indent
    if (scalar_continuation) {
      s = $0
      sub(/[[:space:]]#.*/, "", s)
      s = trim(s)
    } else s = uncomment($0, anchor_quote)
    if (s == "") next
    if (block_scalar && indent > block_indent) next
    block_scalar = 0
    if (!indent && !inside_flow && s ~ /^(---|\.\.\.)([[:space:]]|$)/) {
      if (s ~ /^\.\.\.([[:space:]]|$)/) {
        doc_ended = 1
      } else if (seen_content || doc_ended) {
        report(NR, "multiple YAML documents are not allowed in CI config")
      }
      next
    }
    if (doc_ended) {
      report(NR, "multiple YAML documents are not allowed in CI config")
      doc_ended = 0
    }
    seen_content = 1
    continuing_flow = flow_depth
    if (!continuing_flow) {
      if (indent <= parallel_indent) parallel_indent = 0
      if (!parallel_indent || indent < matrix_indent ||
          (indent == matrix_indent && s !~ /^-([[:space:]]|$)/))
        matrix_indent = 0
    }
    in_matrix = matrix_indent > 0
    if (!inside_flow && !scalar_continuation) track_scalar(s, indent)
    anchors = scalar_continuation ? 0 : count_anchors($0)
    flow_policy_key = flow_checked = 0
    if (flow_depth) {
      check_flow_keys(s)
      if (flow_policy_mapping && flow_policy_key)
        report(NR, "CI policy fields must use block mappings")
    } else {
      flow_policy_mapping = 0
      if (!scalar_continuation && match(s, /^(-[[:space:]]+)?((("([^"\\]|\\.)*"|\047[^\047]*\047)[[:space:]]*:[[:space:]]*|[^: "\047]+[[:space:]]*:[[:space:]]+)([&!][^[:space:]]*[[:space:]]+)*)?[{\[]/)) {
        flow_checked = 1
        check_flow_keys(substr(s, RLENGTH))
      }
    }
    if (!continuing_flow) {
      merge_flow = 0
      if (merge_open) check_merge_line(s, indent)
    } else if (merge_flow) check_merge(s, NR)
    if (s ~ /^(-[[:space:]]+)?\?([[:space:]:]|$)/)
      report(NR, "YAML mapping keys must not use tags, anchors, or explicit key syntax")

    if (retry_flow_line) {
      retry_value = retry_value " " s
      if (!flow_depth) {
        if (retry_mapping) check_retry_mapping(retry_value, retry_flow_line)
        else check_retry_when(retry_value, retry_flow_line)
        retry_flow_line = 0
      }
      next
    }
    if (retry_when_line) {
      if (indent >= retry_when_indent && (s == "-" || s ~ /^-[[:space:]]/)) {
        check_retry_reason(substr(s, 2), NR)
        retry_reasons++
        next
      }
      if (indent > retry_when_indent && s ~ /^\[/) {
        if (flow_depth) {
          retry_mapping = 0
          retry_flow_line = NR
          retry_value = s
        } else check_retry_when(s, NR)
        retry_when_line = 0
        next
      }
      retry_when_line = 0
    }
    if (retry_line && indent <= retry_indent) finish_retry()
    if (retry_line && !retry_field_indent && s ~ /^\{/) {
      if (flow_depth) {
        retry_mapping = 1
        retry_flow_line = retry_line
        retry_value = s
      } else check_retry_mapping(s, retry_line)
      next
    }

    if (tag_line) {
      if (flow) {
        tag_value = tag_value " " s
        if (s ~ /\]$/) {
          saved_tags = tag_value
          finish_list()
        }
        next
      }
      if (block_list && indent > tag_item_indent) {
        if (tag_list) {
          report(NR, "multiline block-form runner tags are unsupported")
          next
        }
      }
      if (indent >= tag_indent && (s == "-" || s ~ /^-[[:space:]]/) && tag_value == "") {
        tag_item_indent = indent
        item = trim(substr(s, 2))
        if (item == "") item = "null"
        if (item ~ /^&[A-Za-z0-9_.-]+[[:space:]]/) {
          name = anchor_name(item)
          track_anchor(name)
          item = trim(substr(item, length(name) + 2))
          scalar[name] = item
          if (item ~ /^[!{]/) unchecked_anchor[name] = 1
        }
        if (tag_list) {
          check_tag(item, NR)
          if (!block_list) saved_tags = "[" item "]"
          else saved_tags = substr(saved_tags, 1, length(saved_tags) - 1) "," item "]"
          block_list = 1
          next
        }
        if (!in_matrix && !in_variables && item !~ /:([[:space:]]|$)/) {
          if (!block_list) saved_tags = "[" item "]"
          else saved_tags = substr(saved_tags, 1, length(saved_tags) - 1) "," item "]"
          block_list = 1
        }
      } else if (indent > tag_indent && tag_value == "" && !block_list && s ~ /^\[/) {
        tag_value = saved_tags = s
        if (s ~ /\]$/) finish_list()
        else flow = 1
        if (tag_list) next
      } else if (tag_list || indent <= tag_indent) {
        finish_list()
      }
    }
    if (continuing_flow) next

    if (!indent) {
      finish_job()
      root_variables = 0
      root_variable_indent = 0
      variables_indent = -1
      workflow = (s ~ /^(workflow|"workflow"|\047workflow\047)[[:space:]]*:([[:space:]]|$)/)
      if (workflow && ++workflows != 1) report(NR, "duplicate workflow mapping")
      workflow_indent = 0
      rules = 0
    }
    field = s
    sub(/^-[[:space:]]+/, "", field)
    if (field ~ /^[!&]/ || field ~ /^\*[^[:space:]]+[[:space:]]*:([[:space:]]|$)/)
      report(NR, "YAML mapping keys must not use tags, anchors, or explicit key syntax")
    if (workflow && indent && !workflow_indent) workflow_indent = indent
    if (workflow && indent && indent == workflow_indent &&
        match(s, /^("([^"\\]|\\.)*"|\047([^\047]|\047\047)*\047|[^:]+)[[:space:]]*:/) &&
        unquote(trim(substr(s, 1, RLENGTH - 1))) == "rules") {
      if (++rule_lists != 1) report(NR, "duplicate workflow.rules list")
      if (trim(substr(s, RLENGTH + 1)) != "")
        report(NR, "workflow.rules must use a block sequence")
      rules = 1
      rules_indent = indent
      next
    }
    if (rules) {
      if (s == "-" || s ~ /^-[[:space:]]/) {
        if (!rule) rule_indent = indent
        if (indent == rule_indent) {
          rule++
          condition = s
          sub(/^-[[:space:]]+if:[[:space:]]*/, "", condition)
          condition = compact(unquote(condition))
          if (rule == 2)
            mirror_workflow = (condition == protected branch "||" mirror_refs web ")")
          if ((rule == 1 && condition != mr) ||
              (rule == 2 && !mirror_workflow && condition != protected branch "||" web ")") ||
              (rule == 3 && condition != branch) ||
              (rule == 4 && condition != (mirror_workflow ? mirror_branch : web)) ||
              (rule == 5 && (!mirror_workflow || condition != web)) || rule > 5)
            report(NR, "incorrect workflow.rules routing or rule order")
          next
        }
      }
      if (indent > rule_indent && rule >= 1) {
        report(NR, "unexpected setting in workflow routing rule")
        next
      }
      if (indent <= rules_indent) rules = 0
    }

    if (field ~ /^[|>][0-9+-]*$/) {
      block_scalar = 1
      block_indent = indent
      next
    }
    if (field ~ /^["\047]/) {
      if (!match(field, /^("([^"\\]|\\.)+"|\047([^\047]|\047\047)+\047)[[:space:]]*:([[:space:]]|$)/)) next
      key = substr(field, 1, RLENGTH)
      sub(/:[[:space:]]*$/, "", key)
      key = unquote(trim(key))
      value = trim(substr(field, RLENGTH + 1))
    } else {
      if (field ~ /^[*{]/ && !scalar_continuation && !in_matrix && !parallel_indent &&
          (variables_indent < 0 || indent <= variables_indent)) {
        # A mapping or alias on its own line is the value of an earlier key.
        if (field ~ /^\{/) {
          flow_policy_mapping = 1
          if (flow_policy_key) report(NR, "CI policy fields must use block mappings")
        } else if (s == field) check_aliases(field, NR)
      }
      if (field ~ /^[\[\]{},]/ || !match(field, /:([[:space:]]|$)/)) next
      key = trim(substr(field, 1, RSTART - 1))
      value = trim(substr(field, RSTART + RLENGTH))
    }
    if (!indent) {
      if (key == "include")
        report(NR, "include is not allowed in this repository\047s CI config")
      if (key !~ reserved && key !~ /^\./) {
        job_line = NR
        job_name = key
        if (key in job_start_line) report(NR, "duplicate job definition: " key)
        job_start_line[key] = NR
      }
      if (key == "variables") {
        if (++variable_maps != 1) report(NR, "duplicate top-level variables mapping")
        root_variables = (value == "")
      }
    } else if (s == field) {
      if (job_line && (!job_indent || indent < job_indent)) {
        job_indent = indent
        job_timeout = job_tags = job_key_seen = 0
      }
      if (root_variables && (!root_variable_indent || indent < root_variable_indent))
        root_variable_indent = indent
    }
    if (key == "BUSBAR_POOL_SUFFIX") {
      report(NR, "BUSBAR_POOL_SUFFIX is retired and forbidden")
    }
    if (key ~ /\\/) report(NR, "escaped YAML keys are unsupported")
    job_property = job_line && s == field && indent == job_indent && indent > 0
    if (indent <= variables_indent) variables_indent = -1
    in_variables = variables_indent >= 0
    if (value ~ /^[|>][0-9+-]*$/) {
      block_scalar = 1
      block_indent = indent + length(s) - length(field)
    }
    if (value ~ /^&[A-Za-z0-9_.-]+([[:space:]]|$)/) {
      name = anchor_name(value)
      value = trim(substr(value, length(name) + 2))
    } else name = ""
    flow_value = strip_properties(value)
    # Keys with spaces, colons, or doubled quotes are not matched above.
    if (!flow_checked && !scalar_continuation && flow_value ~ /^[{\[]/) check_flow_keys(flow_value)
    if (job_property && key == "parallel" && value == "")
      parallel_indent = indent
    if (parallel_indent && !in_matrix && s == field && key == "matrix" && value == "")
      matrix_indent = indent
    parallel_flow_mapping = (job_property && key == "parallel" && flow_value ~ /^\{/)
    variable_mapping = key == "variables" && (value == "" || flow_value ~ /^\{/)
    if (variable_mapping && !in_variables)
      variables_indent = indent + length(s) - length(field)
    if (name != "" && flow_value ~ /^(\{|$)/ &&
        (in_variables || variable_mapping || in_matrix || parallel_indent || parallel_flow_mapping))
      unchecked_anchor[name] = 1
    if (key == "<<") {
      if (workflow)
        report(NR, "YAML merge key << is not allowed in workflow")
      if (job_property && job_key_seen)
        report(NR, "YAML merge key << must appear before other job keys")
      merge_unchecked = (in_variables || in_matrix)
      merge_indent = indent + length(s) - length(field)
      merge_open = merge_node = (flow_value == "")
      merge_sequence = -1
      if (flow_value ~ /^[*\[]/) {
        check_merge(flow_value, NR)
        merge_flow = flow_depth
      }
    } else {
      if (job_property) job_key_seen = 1
      if (!indent && flow_value ~ /^\*/ && (key == "default" || key !~ reserved))
        check_aliases(flow_value, NR)
    }
    if (!inside_flow) {
      flow_policy_mapping = (flow_value ~ /^\{/ && !in_variables && !variable_mapping && !in_matrix && !parallel_flow_mapping)
      if (flow_value ~ /^\{/ && (indent == 0 || key == "<<" ||
          (flow_policy_mapping && flow_policy_key)))
        report(NR, "CI policy fields must use block mappings")
    }
    if (retry_line) {
      if (!retry_field_indent) retry_field_indent = indent
      if (indent != retry_field_indent || field != s) {
        report(NR, "unsupported retry mapping syntax")
        next
      }
      check_retry_field(key, value, NR)
      if (key == "when") {
        if (value == "") {
          retry_when_line = NR
          retry_when_indent = indent
        } else if (value ~ /^\[/ && flow_depth) {
          retry_mapping = 0
          retry_flow_line = NR
          retry_value = value
        } else check_retry_when(value, NR)
      }
      next
    }
    if (indent && key == "retry" && !in_variables && !in_matrix) {
      retry_line = NR
      retry_indent = indent
      if (value ~ /^\{/) {
        if (flow_depth) {
          retry_mapping = 1
          retry_flow_line = NR
          retry_value = value
        } else check_retry_mapping(value, NR)
      } else if (value != "") {
        retry_disabled = (value == "0")
        finish_retry()
      }
    }
    if (indent && key == "timeout" && !in_variables && !in_matrix) {
      duration = unquote(value)
      if (duration !~ /^([3-9]|[1-9][0-9]+)[[:space:]]*(h|hours?)$/)
        report(NR, "timeout must be written in hours and be at least 3h")
      else if (job_property)
        job_timeout = 1
    }
    is_tags = indent && key == "tags" && !in_variables && !in_matrix
    if (is_tags && job_property) {
      if (job_tags) report(NR, "duplicate tags key for job " job_name)
      job_tags = 1
    }
    if (is_tags || name != "") {
      if (name != "") track_anchor(name)
      tag_line = NR
      tag_indent = indent
      tag_list = is_tags
      tag_value = saved_tags = value
      tag_anchor = name
      flow = (value ~ /^\[/ && value !~ /\]$/)
    }
  }
  END {
    if (anchor_quote) report(anchor_quote_line, "unterminated multiline quoted YAML scalar")
    if (flow_depth > 0) report(flow_open_line, "unterminated YAML flow collection")
    if (flow) report(tag_line, "unterminated YAML flow list")
    check_anchors(NR)
    if (retry_flow_line) report(retry_flow_line, "incomplete retry mapping or retry.when list")
    if (retry_line) finish_retry()
    if (tag_line) finish_list()
    finish_job()
    if (rule != (mirror_workflow ? 5 : 4))
      report(NR, "workflow.rules must contain the complete ordered routing rules")
    n_req = split(ENVIRON["REQ_TAGS"], req_lines, "\n")
    for (i = 1; i <= n_req; i++) {
      if (req_lines[i] == "") continue
      eq = index(req_lines[i], "=")
      if (!eq) {
        report(NR, "invalid --require-tag specification: " req_lines[i])
        continue
      }
      rj = substr(req_lines[i], 1, eq - 1)
      rt = substr(req_lines[i], eq + 1)
      if (!((rj, rt) in job_tag_seen)) {
        report((rj in job_start_line) ? job_start_line[rj] : NR, rj " requires runner tag " rt)
      }
    }
    exit failed
  }
' "$file"
