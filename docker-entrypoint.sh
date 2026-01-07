#!/bin/sh

# Exit on any script failures
set -e -o pipefail

if [ "$ENTRYDEBUG" == "TRUE" ]; then
  # Print shell input lines as they are read
  set -v
fi

# Ensure the ppp device exists
[ -c /dev/ppp ] || su-exec root mknod /dev/ppp c 108 0

# Configure PPP keepalive (LCP echo) to prevent idle/NAT timeouts.
# Tunable via env vars; defaults keep echoes every 20s, 5 misses to drop.
PPP_LCP_INTERVAL=${PPP_LCP_INTERVAL:-20}
PPP_LCP_FAILURE=${PPP_LCP_FAILURE:-5}
PPP_LCP_ADAPTIVE=${PPP_LCP_ADAPTIVE:-1}
if [ -n "${PPP_LCP_INTERVAL}" ]; then
  su-exec root sh -c "touch /etc/ppp/options"
  su-exec root sh -c "sed -i '/^lcp-echo-interval[[:space:]]/d;/^lcp-echo-failure[[:space:]]/d;/^lcp-echo-adaptive/d' /etc/ppp/options"
  su-exec root sh -c "printf 'lcp-echo-interval %s\nlcp-echo-failure %s\n' \"${PPP_LCP_INTERVAL}\" \"${PPP_LCP_FAILURE}\" >> /etc/ppp/options"
  case "${PPP_LCP_ADAPTIVE}" in
    1|true|TRUE|yes|YES) su-exec root sh -c "echo 'lcp-echo-adaptive' >> /etc/ppp/options" ;;
  esac
fi

# Generate regex search string
r="^"                          # Required start of variable name
r="${r}\(PORT_FORWARD\|REMOTE_ADDR\)[^=]*="  # Required variable name
r="${r}\(\(tcp\|udp\):\)\?"    # Optional tcp or udp
r="${r}\(\(\d\{1,5\}\):\)\?"   # Optional LOCAL_PORT
r="${r}[a-zA-Z0-9.-]\+"        # Required REMOTE_HOST (ip or hostname)
r="${r}:\d\{1,5\}"             # Required REMOTE_PORT
r="${r}$"                      # Required end of variable contents

# Create a space separated list of forwarded ports. Pause immediate script
# termination on non-zero exits to permit use without port forwarding.
set +e
forwards=$(
  env \
  | grep "${r}" \
  | cut -d= -f2-
)
set -e

# Remove our old socat entries from ip-up
sed '/^socat/d' -i /etc/ppp/ip-up

# Iterate over all REMOTE_ADDR.* environment variables and create ppp ip-up 
# scripts
for forward in ${forwards}; do

  # Replace colons with spaces add them into a bash array
  colons=$(echo "${forward}" | grep -o ':' | wc -l)

  if [ "${colons}" -eq "3" ]; then
    PROTOCOL=$(echo "${forward}" | cut -d: -f1)
    LOCAL_PORT=$(echo "${forward}" | cut -d: -f2)
    REMOTE_HOST=$(echo "${forward}" | cut -d: -f3)
    REMOTE_PORT=$(echo "${forward}" | cut -d: -f4)

  elif [ "${colons}" -eq "2" ]; then
    PROTOCOL="tcp"
    LOCAL_PORT=$(echo "${forward}" | cut -d: -f1)
    REMOTE_HOST=$(echo "${forward}" | cut -d: -f2)
    REMOTE_PORT=$(echo "${forward}" | cut -d: -f3)

  elif [ "${colons}" -eq "1" ]; then
    PROTOCOL="tcp"
    LOCAL_PORT="1111"
    REMOTE_HOST=$(echo "${forward}" | cut -d: -f1)
    REMOTE_PORT=$(echo "${forward}" | cut -d: -f2)

  else
    printf 'Unrecognized PORT_FORWARD(*) value: "%s"\n' "${address}" >&2
    exit 1
  fi

  # Use ppp's ip-up script to start the socat tunnels. In testing, this works 
  # well with one exception being hostname resolution doesnt happen within the
  # VPN.
  # For future attemps at solving this issue: dig/drill resolve properly after
  # VPN is established whereas `getent hosts` and whatver ping/ssh use do not.
  # It seems potentially related to musl and would be worth testing if this 
  # docker image should base of debian instead of alpine.
  echo "socat ${PROTOCOL}-l:${LOCAL_PORT},fork,reuseaddr ${PROTOCOL}:${REMOTE_HOST}:${REMOTE_PORT} &" \
      >> "/etc/ppp/ip-up"

done

# Force all args into openfortivpn
if [ "$1" = "openfortivpn" ]; then
  shift
fi

exec openfortivpn "$@"
