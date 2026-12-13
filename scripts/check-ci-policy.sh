#!/bin/sh
# Check the repository's CI YAML conventions. Policy-bearing mappings must
# use block form. Tag sequences may use flow form, block form, or anchors.
set -eu
file=${1:-.gitlab-ci.yml}
LC_ALL=C awk '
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
  function uncomment(s,    i, c, q) {
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (q == dq && c == "\\") i++
      else if (q && c == q) q = ""
      else if (!q && (c == sq || c == dq)) q = c
      else if (!q && c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[[:space:]]/))
        return trim(substr(s, 1, i - 1))
    }
    return trim(s)
  }
  function compact(s,    i, c, quoted, out) {
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (c == dq) quoted = !quoted
      if (quoted || c !~ /[[:space:]]/) out = out c
    }
    return out
  }
  function report(line, message) {
    print FILENAME ":" line ": " message
    failed = 1
  }
  function anchor_name(s) {
    return substr(s, 2, match(s " ", /[[:space:]]/) - 2)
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
    s = unquote(s)
    if (s ~ /^(native|nix|linux|x86)$/)
      report(line, "unprotected runner tag " s)
    else if (s !~ /^[A-Za-z0-9_.-]+(\$\{BUSBAR_POOL_SUFFIX\})?$/)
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
      if (tag_value != "block") check_list(tag_value, tag_line)
      if (tag_anchor != "") sequence[tag_anchor] = saved_tags
    } else if (tag_anchor != "") {
      if (tag_value ~ /^\[/) sequence[tag_anchor] = tag_value
      else if (tag_value == "block") sequence[tag_anchor] = saved_tags
      else if (tag_value != "") scalar[tag_anchor] = tag_value
    }
    tag_line = tag_list = flow = 0
    tag_value = tag_anchor = saved_tags = ""
  }
  BEGIN {
    sq = sprintf("%c", 39)
    dq = sprintf("%c", 34)
    mr = "$CI_PIPELINE_SOURCE==" dq "merge_request_event" dq
    branch = "$CI_COMMIT_BRANCH==$CI_DEFAULT_BRANCH"
    web = "$CI_PIPELINE_SOURCE==" dq "web" dq
    protected = "$CI_COMMIT_REF_PROTECTED==" dq "true" dq "&&("
    mirror_refs = "$CI_COMMIT_BRANCH=~/^(qa|main)$/||$CI_COMMIT_TAG=~/^v[0-9]/||"
  }
  {
    indent = match($0, /[^ ]/) - 1
    if (indent < 0) next
    s = uncomment($0)
    if (s == "") next
    if (block_scalar && indent > block_indent) next
    block_scalar = 0

    if (tag_line) {
      if (flow) {
        tag_value = tag_value " " s
        if (s ~ /\]$/) {
          saved_tags = tag_value
          finish_list()
        }
        next
      }
      if (indent >= tag_indent && s ~ /^-[[:space:]]/ && (tag_value == "" || tag_value == "block")) {
        item = trim(substr(s, 2))
        if (item ~ /^&[A-Za-z0-9_.-]+[[:space:]]/) {
          name = anchor_name(item)
          item = trim(substr(item, length(name) + 2))
          scalar[name] = item
        }
        if (tag_list) check_tag(item, NR)
        if (tag_value == "") saved_tags = "[" item "]"
        else saved_tags = substr(saved_tags, 1, length(saved_tags) - 1) "," item "]"
        tag_value = "block"
        next
      }
      if (indent > tag_indent && tag_value == "" && s ~ /^\[/) {
        tag_value = saved_tags = s
        if (s ~ /\]$/) finish_list()
        else flow = 1
        next
      }
      finish_list()
    }

    if (!indent) {
      workflow = (s ~ /^(workflow|"workflow"|\047workflow\047):[[:space:]]*$/)
      if (workflow && ++workflows != 1) report(NR, "duplicate workflow mapping")
      rules = 0
    }
    if (workflow && s ~ /^rules:[[:space:]]*$/) {
      if (++rule_lists != 1) report(NR, "duplicate workflow.rules list")
      rules = 1
      rules_indent = indent
      next
    }
    if (rules) {
      if (s ~ /^-[[:space:]]/) {
        if (!rule) rule_indent = indent
        if (indent == rule_indent) {
          rule++
          condition = s
          sub(/^-[[:space:]]+if:[[:space:]]*/, "", condition)
          condition = compact(unquote(condition))
          if ((rule == 1 && condition != mr) ||
              (rule == 2 && condition != protected branch "||" web ")" &&
                            condition != protected branch "||" mirror_refs web ")") ||
              (rule == 3 && condition != branch))
            report(NR, "incorrect workflow.rules routing or rule order")
          next
        }
      }
      if (indent > rule_indent && rule >= 1 && rule <= 3) {
        suffix = compact(s)
        if (rule == 2 && suffix == "variables:{BUSBAR_POOL_SUFFIX:" dq "-protected" dq "}" && !protected_suffix)
          protected_suffix = 1
        else
          report(NR, "unexpected setting in workflow routing rule")
        next
      }
      if (indent <= rules_indent) rules = 0
    }

    field = s
    sub(/^-[[:space:]]+/, "", field)
    if (field ~ /^[|>][0-9+-]*$/) {
      block_scalar = 1
      block_indent = indent
      next
    }
    if (field !~ /^("[^"]+"|\047[^\047]+\047|[A-Za-z0-9_.<>-]+):([[:space:]]|$)/) next
    match(field, /^("[^"]+"|\047[^\047]+\047|[A-Za-z0-9_.<>-]+):/)
    key = unquote(substr(field, 1, RLENGTH - 1))
    value = trim(substr(field, RLENGTH + 1))
    if (key ~ /\\/) report(NR, "escaped YAML keys are unsupported")
    if (value ~ /^[|>][0-9+-]*$/) {
      block_scalar = 1
      block_indent = indent
    }
    if (value ~ /^&[A-Za-z0-9_.-]+([[:space:]]|$)/) {
      name = anchor_name(value)
      value = trim(substr(value, length(name) + 2))
    } else name = ""
    if (value ~ /^\{/ && (indent == 0 || key == "<<" ||
        value ~ /(^|[,{[:space:]])["\047]?(timeout|tags)["\047]?[[:space:]]*:/))
      report(NR, "CI policy fields must use block mappings")
    if (key == "timeout") {
      duration = unquote(value)
      if (duration !~ /^([3-9]|[1-9][0-9]+)[[:space:]]*(h|hours?)$/)
        report(NR, "timeout must be written in hours and be at least 3h")
    }
    if (key == "tags" || name != "") {
      tag_line = NR
      tag_indent = indent
      tag_list = (key == "tags")
      tag_value = saved_tags = value
      tag_anchor = name
      flow = (value ~ /^\[/ && value !~ /\]$/)
    }
  }
  END {
    if (tag_line) finish_list()
    if (rule < 3 || !protected_suffix)
      report(NR, "workflow.rules must assign the protected runner suffix before the default-branch fallback")
    exit failed
  }
' "$file"
