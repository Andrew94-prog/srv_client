# Tests of the modification policy with authorized user:
# POST/PUT/DELETE requests without authorization are redirected
# to /authorization.html, authorized user can modify files only
# inside own /storage/<login>/ directory, everything else
# (including /, /static and /files) is read-only

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="storage restriction"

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
USER_DIR="/storage/$USER_LOGIN"

# Checksums of protected files before modification attempts
idx_md5=$(md5sum "$BASE_DIR/index.html" 2>/dev/null | awk '{print $1}')
hello_md5=$(md5sum "$BASE_DIR/files/hello.txt" 2>/dev/null | \
        awk '{print $1}')
css_md5=$(md5sum "$BASE_DIR/static/style.css" 2>/dev/null | \
        awk '{print $1}')

# Modifications inside own /storage/ directory are allowed
check "PUT inside own directory" 201 "$(printf 'v1' | \
        req -X PUT --data-binary @- -H "$COOKIE" \
        "$BASE_URL$USER_DIR/rw.txt")"
check "PUT replace inside own directory" 204 "$(printf 'v2' | \
        req -X PUT --data-binary @- -H "$COOKIE" \
        "$BASE_URL$USER_DIR/rw.txt")"
check "POST inside own directory" 200 "$(printf 'p' | \
        req -X POST --data-binary @- -H "$COOKIE" \
        "$BASE_URL$USER_DIR/rw2.txt")"
check "GET inside own directory" 200 "$(req -H "$COOKIE" \
        "$BASE_URL$USER_DIR/rw.txt")"
check "DELETE inside own directory" 204 \
        "$(req -X DELETE -H "$COOKIE" "$BASE_URL$USER_DIR/rw.txt")"
check "DELETE missing inside own directory" 404 \
        "$(req -X DELETE -H "$COOKIE" "$BASE_URL$USER_DIR/missing.txt")"

# Requests without authorization are redirected to
# /authorization.html, nothing is modified
check "PUT without authorization" 303 "$(printf 'x' | \
        req -X PUT --data-binary @- "$BASE_URL$USER_DIR/anon.txt")"
check "POST without authorization" 303 "$(printf 'x' | \
        req -X POST --data-binary @- "$BASE_URL$USER_DIR/anon.txt")"
check "DELETE without authorization" 303 \
        "$(req -X DELETE "$BASE_URL$USER_DIR/anon.txt")"
check "no file stored for unauthorized request" "no" \
        "$([ -f "$BASE_DIR$USER_DIR/anon.txt" ] && echo yes || echo no)"

# Modifications outside own directory are forbidden
for target in / /index.html /static/x.css /files/hello.txt \
              /storage /storage/other_user; do
    check "PUT $target" 403 "$(printf 'hacked' | \
            req -X PUT --data-binary @- -H "$COOKIE" \
            "$BASE_URL$target")"
    check "POST $target" 403 "$(printf 'hacked' | \
            req -X POST --data-binary @- -H "$COOKIE" \
            "$BASE_URL$target")"
    check "DELETE $target" 403 "$(req -X DELETE -H "$COOKIE" \
            "$BASE_URL$target")"
done
check "DELETE /static directory" 403 \
        "$(req -X DELETE -H "$COOKIE" "$BASE_URL/static")"

# Protected files must stay unchanged
check "index.html unchanged" "$idx_md5" \
        "$(md5sum "$BASE_DIR/index.html" 2>/dev/null | awk '{print $1}')"
check "files/hello.txt unchanged" "$hello_md5" \
        "$(md5sum "$BASE_DIR/files/hello.txt" 2>/dev/null | \
        awk '{print $1}')"
check "static/style.css unchanged" "$css_md5" \
        "$(md5sum "$BASE_DIR/static/style.css" 2>/dev/null | \
        awk '{print $1}')"
check "GET / still works" 200 "$(req "$BASE_URL/")"

rm -f "$BASE_DIR$USER_DIR/rw.txt" "$BASE_DIR$USER_DIR/rw2.txt"

finish
