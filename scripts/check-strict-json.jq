# A leaf path includes its key or index. A close event repeats the last
# child's path, so its parent container is the frame being closed.
reduce inputs as $event ([];
  $event[0] as $path |
  ($path | length) as $depth |
  if ($event | length) == 1 then
    .[:($depth - 1)]
  elif ($event[1] | type == "number" and (isnan or isinfinite)) then
    "" | halt_error(11)
  else
    # Ancestor edges already entered are represented by the open frames.
    # Empty containers arrive as leaves and never add their own frame.
    reduce range(([0, length - 1] | max); $depth) as $i (.;
      $path[$i] as $key |
      if ($key | type) == "number" then
        .[$i] = {}
      elif (.[$i] // {} | has($key)) then
        "" | halt_error(10)
      else
        .[$i][$key] = true
      end)
  end) | true
