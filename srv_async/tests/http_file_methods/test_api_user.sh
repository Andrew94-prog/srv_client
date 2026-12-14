# Tests of /api/user/ requests in POST method: creation of new
# user, login as existing user with password checking and logout
# with invalidation of current session cookie in database and
# in cookie cache of worker

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="api user"

# ------------------------------------------------------------------
# Creation of new user

API_USER=$(unique_login)
resp=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"api_pw\"}" \
        "$BASE_URL/api/user/create")
check "create status line" "HTTP/1.1 201 Created" \
        "$(echo "$resp" | head -1 | tr -d '\r')"
API_COOKIE=$(echo "$resp" | tr -d '\r' | grep -i '^set-cookie:' | \
        sed 's/.*srv_session=\([^;]*\).*/\1/')
check "create sets session cookie" "yes" \
        "$([ -n "$API_COOKIE" ] && echo yes || echo no)"
check "personal directory created" "yes" \
        "$([ -d "$BASE_DIR/storage/$API_USER" ] && echo yes || echo no)"

# New user can login immediately: the user record is marked
# valid only after all operations of creation succeeded
line=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"api_pw\"}" \
        "$BASE_URL/api/user/login" | head -1 | tr -d '\r')
check "new user can login" "HTTP/1.1 200 OK" "$line"

check "create with taken login" 409 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"other\"}" \
        "$BASE_URL/api/user/create")"
check "create with invalid login" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d '{"login": "../etc", "password": "x"}' \
        "$BASE_URL/api/user/create")"
check "create with empty password" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"u$RANDOM\", \"password\": \"\"}" \
        "$BASE_URL/api/user/create")"
check "create with broken json" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d 'not json' "$BASE_URL/api/user/create")"

# ------------------------------------------------------------------
# Login as existing user

LOGIN_USER=$(unique_login)
new_user_cookie "$LOGIN_USER" "login_pw" >/dev/null

check "login with wrong password" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$LOGIN_USER\", \"password\": \"WRONG\"}" \
        "$BASE_URL/api/user/login")"
check "login with unknown user" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"no_such_user_$RANDOM\", \"password\": \"x\"}" \
        "$BASE_URL/api/user/login")"
check "login with broken json body" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d 'garbage' "$BASE_URL/api/user/login")"

line=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$LOGIN_USER\", \"password\": \"login_pw\"}" \
        "$BASE_URL/api/user/login" | head -1 | tr -d '\r')
check "login with correct password" "HTTP/1.1 200 OK" "$line"

# Every login generates a new cookie, all cookies of the user
# keep authorizing requests to the personal storage
C1=$(login_user_cookie "$LOGIN_USER" "login_pw")
C2=$(login_user_cookie "$LOGIN_USER" "login_pw")
check "new cookie differs from previous" "no" \
        "$([ -n "$C1" ] && [ "$C1" = "$C2" ] && echo yes || echo no)"
check "first cookie authorizes storage" 201 "$(printf 'c1' | \
        req -X PUT --data-binary @- \
        -H "Cookie: srv_session=$C1" \
        "$BASE_URL/storage/$LOGIN_USER/c1.txt")"
check "second cookie authorizes storage" 201 "$(printf 'c2' | \
        req -X PUT --data-binary @- \
        -H "Cookie: srv_session=$C2" \
        "$BASE_URL/storage/$LOGIN_USER/c2.txt")"

# ------------------------------------------------------------------
# Logout of current session: cookie is invalidated in database
# and in cookie cache of the worker

LOGOUT_USER=$(unique_login)
new_user_cookie "$LOGOUT_USER" "logout_pw" >/dev/null
LC1=$(login_user_cookie "$LOGOUT_USER" "logout_pw")
LC2=$(login_user_cookie "$LOGOUT_USER" "logout_pw")
if [ -z "$LC1" ] || [ -z "$LC2" ]; then
    echo "FAIL: could not login user for logout checks"
    exit 1
fi
LC1H="Cookie: srv_session=$LC1"
LC2H="Cookie: srv_session=$LC2"

check "logout status" 200 "$(req -X POST --data-binary '' \
        -H "$LC1H" "$BASE_URL/api/user/logout")"

resp=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" -H "$LC1H" \
        --data-binary '' "$BASE_URL/api/user/logout")
case "$resp" in
    *"ax-Age=0"*) clear_cookie="yes" ;;
    *)            clear_cookie="no" ;;
esac
check "logout clears cookie on client" "yes" "$clear_cookie"
body=$(echo "$resp" | tail -1)
case "$body" in
    *"logged out"*) logout_body="yes" ;;
    *)              logout_body="no" ;;
esac
check "logout reports status in json body" "yes" "$logout_body"

# The storage request immediately after logout is sent on the
# same connection, so it is served by the same worker: it must
# be unauthorized, because logout removed the cookie from
# database and from cache of this worker. Curl writes out once
# per transfer, so two statuses concatenate
out=$(curl -s -o /dev/null -o /dev/null -w '%{http_code}' -m 10 \
        -X POST --data-binary '' -H "Host: $HOST_NAME" -H "$LC1H" \
        "$BASE_URL/api/user/logout" \
        "$BASE_URL/storage/$LOGOUT_USER/probe.txt")
check "storage request after logout on same connection" \
        "200303" "$out"

# Other sessions of the same user are not affected by logout
check "second session of same user survives" 200 "$(printf 'x' | \
        req -X POST --data-binary @- -H "$LC2H" \
        "$BASE_URL/storage/$LOGOUT_USER/survives.txt")"

check "logout without session cookie" 403 "$(req -X POST \
        --data-binary '' "$BASE_URL/api/user/logout")"

rm -f "$BASE_DIR/storage/$LOGIN_USER/c1.txt" \
      "$BASE_DIR/storage/$LOGIN_USER/c2.txt" \
      "$BASE_DIR/storage/$LOGOUT_USER/survives.txt" \
      "$BASE_DIR/storage/$LOGOUT_USER/probe.txt"

finish
