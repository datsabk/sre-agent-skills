# _sanitize.jq - make a captured kubectl/HTTP JSON document safe and stable to share.
# Canonical copy: lib/_sanitize.jq (synced into skills/*/scripts/ by `make sync`).
# Removes uid/resourceVersion/managedFields/selfLink and last-applied annotations,
# rebases every ISO8601 timestamp so $captured_at maps to $epoch, and masks IPv4
# addresses to 192.0.2.<last octet>. Used only for recording (not in analysis).

def _ts_re: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$";

def _clean($delta):
  if type == "object" then
    del(.uid, .resourceVersion, .managedFields, .selfLink)
    | if (.annotations | type) == "object"
      then .annotations |= del(.["kubectl.kubernetes.io/last-applied-configuration"])
      else . end
    | with_entries(.value |= _clean($delta))
  elif type == "array" then map(_clean($delta))
  elif type == "string" then
    if test(_ts_re) then (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) + $delta | todate
    else gsub("[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.(?<d>[0-9]{1,3})"; "192.0.2.\(.d)")
    end
  else .
  end;

def sanitize($captured_at; $epoch):
  (($epoch | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)
   - ($captured_at | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)) as $delta
  | _clean($delta);
