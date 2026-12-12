# Tests of POST requests: handling of /api/user/ requests (creation
# of new users, login), storing of files in own /storage/ directory
# and creation of directories for targets ending with '/'. Server
# must create all missing directories of the path step by step,
# already existing directories are skipped

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="post request"

# User authorized for this run of suite: COOKIE contains value
# of Cookie header field with its session cookie
USER_LOGIN=$(unique_login)
USER_PASSWORD="suite_pw_123"
USER_COOKIE=$(new_user_cookie "$USER_LOGIN" "$USER_PASSWORD")
if [ -z "$USER_COOKIE" ]; then
    echo "FAIL: could not create user for suite"
    exit 1
fi
COOKIE="Cookie: srv_session=$USER_COOKIE"
STORE="$BASE_URL/storage/$USER_LOGIN"
STORE_DIR="$BASE_DIR/storage/$USER_LOGIN"

# ------------------------------------------------------------------
# POST requests to /api/user/

API_USER=$(unique_login)
resp=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"api_pw\"}" \
        "$BASE_URL/api/user/create")
check "api user create status line" "HTTP/1.1 201 Created" \
        "$(echo "$resp" | head -1 | tr -d '\r')"
API_COOKIE=$(echo "$resp" | tr -d '\r' | grep -i '^set-cookie:' | \
        sed 's/.*srv_session=\([^;]*\).*/\1/')
check "api user create sets cookie" "yes" \
        "$([ -n "$API_COOKIE" ] && echo yes || echo no)"

line=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"api_pw\"}" \
        "$BASE_URL/api/user/login" | head -1 | tr -d '\r')
check "api user login" "HTTP/1.1 200 OK" "$line"

check "api user login with wrong password" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$API_USER\", \"password\": \"WRONG\"}" \
        "$BASE_URL/api/user/login")"
check "api user create with broken json" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d 'not json' "$BASE_URL/api/user/create")"
check "api unknown endpoint" 501 "$(req -X POST --data-binary '' \
        "$BASE_URL/api/user/unknown")"

# The /api/control plug is covered by test_api_control.sh

# ------------------------------------------------------------------
# POST /api/user/logout: invalidation of current session cookie
# in database and in cache

LOGOUT_USER=$(unique_login)
new_user_cookie "$LOGOUT_USER" "api_pw" >/dev/null
LC1=$(login_user_cookie "$LOGOUT_USER" "api_pw")
LC2=$(login_user_cookie "$LOGOUT_USER" "api_pw")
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

rm -f "$BASE_DIR/storage/$LOGOUT_USER/survives.txt" \
      "$BASE_DIR/storage/$LOGOUT_USER/probe.txt"

# ------------------------------------------------------------------
# POST requests storing files

check "file POST without authorization" 303 "$(printf 'x' | \
        req -X POST --data-binary @- "$STORE/anon.txt")"
check "file POST in other user storage" 403 "$(printf 'x' | \
        req -X POST --data-binary @- -H "$COOKIE" \
        "$BASE_URL/storage/other_user/f.txt")"
check "file POST outside storage" 403 "$(printf 'x' | \
        req -X POST --data-binary @- -H "$COOKIE" \
        "$BASE_URL/static/x.css")"

body=$(printf 'post v1' | curl -s -X POST --data-binary @- \
        -H "Host: $HOST_NAME" -H "$COOKIE" "$STORE/file.txt")
case "$body" in
    *"created"*) file_created="yes" ;;
    *)            file_created="no" ;;
esac
check "file create reports creation" "yes" "$file_created"

body=$(printf 'post v2' | curl -s -X POST --data-binary @- \
        -H "Host: $HOST_NAME" -H "$COOKIE" "$STORE/file.txt")
case "$body" in
    *"replaced"*) file_replaced="yes" ;;
    *)            file_replaced="no" ;;
esac
check "file replace reports replacement" "yes" "$file_replaced"
check "stored file content" "post v2" \
        "$(cat "$STORE_DIR/file.txt" 2>/dev/null)"

# ------------------------------------------------------------------
# POST requests creating directories

check "dir POST without authorization" 303 "$(req -X POST \
        --data-binary '' "$STORE/anon_dir/")"
check "dir POST in other user storage" 403 "$(req -X POST \
        --data-binary '' -H "$COOKIE" \
        "$BASE_URL/storage/other_user/d/")"
check "dir POST outside storage" 403 "$(req -X POST \
        --data-binary '' -H "$COOKIE" "$BASE_URL/static/newdir/")"

# Own storage root already exists after creation of user
body=$(curl -s -X POST --data-binary '' -H "Host: $HOST_NAME" \
        -H "$COOKIE" "$STORE/")
case "$body" in
    *"already exists"*) root_exists="yes" ;;
    *)                  root_exists="no" ;;
esac
check "own storage root already exists" "yes" "$root_exists"

# Deep path: all missing directories are created step by step
check "create directories of deep path" 200 "$(req -X POST \
        --data-binary '' -H "$COOKIE" "$STORE/depth1/depth2/depth3/")"
check "first directory created" "yes" \
        "$([ -d "$STORE_DIR/depth1" ] && echo yes || echo no)"
check "second directory created" "yes" \
        "$([ -d "$STORE_DIR/depth1/depth2" ] && echo yes || echo no)"
check "third directory created" "yes" \
        "$([ -d "$STORE_DIR/depth1/depth2/depth3" ] && echo yes \
        || echo no)"

# Path partially exists: only missing directories are added,
# existing part stays untouched
check "create path with existing part" 200 "$(req -X POST \
        --data-binary '' -H "$COOKIE" \
        "$STORE/depth1/branch2/branch3/")"
check "existing part untouched" "yes" \
        "$([ -d "$STORE_DIR/depth1/depth2/depth3" ] && echo yes \
        || echo no)"
check "missing parts created" "yes" \
        "$([ -d "$STORE_DIR/depth1/branch2/branch3" ] && echo yes \
        || echo no)"

# Repeated request reports already existing directory
body=$(curl -s -X POST --data-binary '' -H "Host: $HOST_NAME" \
        -H "$COOKIE" "$STORE/depth1/depth2/depth3/")
case "$body" in
    *"already exists"*) dir_exists="yes" ;;
    *)                  dir_exists="no" ;;
esac
check "repeated request reports existing directory" "yes" "$dir_exists"

# Regular file can not become a directory
check "file at target path" 409 "$(req -X POST --data-binary '' \
        -H "$COOKIE" "$STORE/file.txt/")"
check "file in the middle of path" 409 "$(req -X POST \
        --data-binary '' -H "$COOKIE" "$STORE/file.txt/deeper/")"

# Query string does not break directory detection
check "target with query string" 200 "$(req -X POST \
        --data-binary '' -H "$COOKIE" "$STORE/querydir/?param=1")"
check "directory with query string created" "yes" \
        "$([ -d "$STORE_DIR/querydir" ] && echo yes || echo no)"

# File can be stored inside created directories
check "file inside created directory" 200 "$(printf 'nested' | \
        req -X POST --data-binary @- -H "$COOKIE" \
        "$STORE/depth1/depth2/depth3/nested.txt")"
check "content of nested file" "nested" \
        "$(cat "$STORE_DIR/depth1/depth2/depth3/nested.txt" \
        2>/dev/null)"

rm -f "$STORE_DIR/file.txt" \
      "$STORE_DIR/depth1/depth2/depth3/nested.txt"

finish
