# Tests of POST requests: storing of files in own /storage/
# directory and creation of directories for targets ending
# with '/'. Server must create all missing directories of the
# path step by step, already existing directories are skipped.
# The /api/user/ operations are covered by test_api_user.sh,
# the /api/control plug by test_api_control.sh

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
# POST requests to unknown /api/ paths

check "api unknown endpoint" 501 "$(req -X POST --data-binary '' \
        "$BASE_URL/api/user/unknown")"

# The /api/user/ operations are covered by test_api_user.sh,
# the /api/control plug by test_api_control.sh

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
