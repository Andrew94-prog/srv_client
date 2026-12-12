# Tests of the /api/control plug in POST requests: the plug must
# be available for unauthorized requests and reply that handling
# of /api/control requests is not implemented yet

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="api control"

# User for checks on behalf of authorized requests
USER_LOGIN=$(unique_login)
USER_PASSWORD="suite_pw_123"
USER_COOKIE=$(new_user_cookie "$USER_LOGIN" "$USER_PASSWORD")
if [ -z "$USER_COOKIE" ]; then
    echo "FAIL: could not create user for suite"
    exit 1
fi
COOKIE="Cookie: srv_session=$USER_COOKIE"

# ------------------------------------------------------------------
# Plug is available for unauthorized requests

check "plug without authorization" 501 "$(req -X POST \
        --data-binary '' "$BASE_URL/api/control")"

line=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        --data-binary '' "$BASE_URL/api/control" | head -1 | tr -d '\r')
check "plug status line with reason phrase" \
        "HTTP/1.1 501 Not Implemented" "$line"

body=$(curl -s -X POST --data-binary '' -H "Host: $HOST_NAME" \
        "$BASE_URL/api/control")
case "$body" in
    *"/api/control requests"*) plug_body="yes" ;;
    *)                         plug_body="no" ;;
esac
check "plug body names the target" "yes" "$plug_body"

# ------------------------------------------------------------------
# Plug covers the target and all paths under /api/control/,
# for authorized users as well

check "plug of authorized user" 501 "$(req -X POST \
        --data-binary '' -H "$COOKIE" "$BASE_URL/api/control")"
check "plug of target with trailing '/'" 501 "$(req -X POST \
        --data-binary '' "$BASE_URL/api/control/")"
check "plug of sub-path" 501 "$(req -X POST --data-binary '' \
        "$BASE_URL/api/control/status")"
check "plug with query string" 501 "$(req -X POST --data-binary '' \
        "$BASE_URL/api/control?param=1")"

# Sibling path sharing the prefix does not hit the plug and
# gets the generic api response
check "sibling path status" 501 "$(req -X POST --data-binary '' \
        "$BASE_URL/api/controlfoo")"
body=$(curl -s -X POST --data-binary '' -H "Host: $HOST_NAME" \
        "$BASE_URL/api/controlfoo")
case "$body" in
    *"/api/control requests"*) sibling_body="yes" ;;
    *)                        sibling_body="no" ;;
esac
check "sibling path gets generic api response" "no" "$sibling_body"

# ------------------------------------------------------------------
# Other methods to /api/control: only POST serves the plug,
# other methods follow their own routing

check "GET of control target" 501 \
        "$(req "$BASE_URL/api/control")"
check "HEAD of control target" 501 \
        "$(req -I "$BASE_URL/api/control")"
check "PUT without authorization redirects" 303 "$(printf 'x' | \
        req -X PUT --data-binary @- "$BASE_URL/api/control")"
check "PUT of authorized user" 501 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$COOKIE" \
        "$BASE_URL/api/control")"
check "DELETE without authorization redirects" 303 \
        "$(req -X DELETE "$BASE_URL/api/control")"
check "DELETE of authorized user" 501 \
        "$(req -X DELETE -H "$COOKIE" "$BASE_URL/api/control")"

finish
