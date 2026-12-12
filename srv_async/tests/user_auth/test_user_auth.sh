# Tests of multi-user authorization: anonymous access rules,
# creation of new users via /api/user/create, login via
# /api/user/login with password checking, authorization by
# cookie and isolation of personal /storage/ directories

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="user authorization"

ALICE=$(unique_login)
BOB=$(unique_login)

# ------------------------------------------------------------------
# Anonymous access: everything except /storage/ is readable

check "GET / without authorization" 200 "$(req "$BASE_URL/")"
check "GET /static without authorization" 200 \
        "$(req "$BASE_URL/static/style.css")"
check "GET /authorization.html" 200 \
        "$(req "$BASE_URL/authorization.html")"
check "GET missing page" 404 "$(req "$BASE_URL/no_such_page")"

# Access to /storage/ without authorization redirects to
# the authorization page
# The /storage directory itself is not served: it is a directory,
# and the authorization check applies only to paths inside it
check "GET /storage directory" 404 "$(req "$BASE_URL/storage")"
check "GET file in /storage without authorization" 303 \
        "$(req "$BASE_URL/storage/someone/file.txt")"
check "GET with unknown cookie" 303 "$(req \
        -H "Cookie: srv_session=00000000000000000000000000000000" \
        "$BASE_URL/storage/someone/file.txt")"
loc=$(curl -s -i -m 10 -H "Host: $HOST_NAME" \
        "$BASE_URL/storage/someone/file.txt" | tr -d '\r' | \
        grep -i '^location:' | awk '{print $2}')
check "redirect points to authorization page" \
        "/authorization.html" "$loc"
check "PUT without authorization redirects" 303 "$(printf 'x' | \
        req -X PUT --data-binary @- \
        "$BASE_URL/storage/someone/f.txt")"
check "DELETE without authorization redirects" 303 \
        "$(req -X DELETE "$BASE_URL/storage/someone/f.txt")"
check "POST dir without authorization redirects" 303 "$(req -X POST \
        --data-binary '' "$BASE_URL/storage/someone/dir/")"

# ------------------------------------------------------------------
# Creation of new users

resp=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$ALICE\", \"password\": \"alice_pw\"}" \
        "$BASE_URL/api/user/create")
check "create user alice" "HTTP/1.1 201 Created" \
        "$(echo "$resp" | head -1 | tr -d '\r')"
ALICE_COOKIE=$(echo "$resp" | tr -d '\r' | grep -i '^set-cookie:' | \
        sed 's/.*srv_session=\([^;]*\).*/\1/')
check "create user returns cookie" "yes" \
        "$([ -n "$ALICE_COOKIE" ] && echo yes || echo no)"
check "user directory created" "yes" \
        "$([ -d "$BASE_DIR/storage/$ALICE" ] && echo yes || echo no)"

BOB_COOKIE=$(new_user_cookie "$BOB" "bob_pw")
check "create user bob returns cookie" "yes" \
        "$([ -n "$BOB_COOKIE" ] && echo yes || echo no)"

check "create user with taken login" 409 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$ALICE\", \"password\": \"other\"}" \
        "$BASE_URL/api/user/create")"
check "create user with invalid login" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d '{"login": "../etc", "password": "x"}' \
        "$BASE_URL/api/user/create")"
check "create user with empty password" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"u$RANDOM\", \"password\": \"\"}" \
        "$BASE_URL/api/user/create")"
check "create user with broken json" 400 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d 'not a json' "$BASE_URL/api/user/create")"
check "no directory for invalid login" "no" \
        "$([ -d "$BASE_DIR/storage/../etc" ] && echo yes || echo no)"

# Only POST serves /api/user/ requests; PUT/DELETE to /api/
# require authorization before the api routing
check "GET /api/user/login" 501 "$(req "$BASE_URL/api/user/login")"
check "PUT /api/user/create without authorization" 303 \
        "$(printf 'x' | \
        req -X PUT --data-binary @- "$BASE_URL/api/user/create")"
check "DELETE /api/user/login without authorization" 303 \
        "$(req -X DELETE "$BASE_URL/api/user/login")"
check "PUT /api/user/create authorized" 501 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "Cookie: srv_session=$ALICE_COOKIE" \
        "$BASE_URL/api/user/create")"
check "DELETE /api/user/login authorized" 501 "$(req -X DELETE \
        -H "Cookie: srv_session=$ALICE_COOKIE" \
        "$BASE_URL/api/user/login")"

# ------------------------------------------------------------------
# Login as existing user with password checking

check "login with wrong password" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$ALICE\", \"password\": \"WRONG\"}" \
        "$BASE_URL/api/user/login")"
check "login with unknown user" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d '{"login": "no_such_user", "password": "x"}' \
        "$BASE_URL/api/user/login")"
# Any login failure returns 403 without details — including a
# broken json body, which yields an empty login/password pair
check "login with broken json body" 403 "$(curl -s -o /dev/null \
        -w '%{http_code}' -m 10 -X POST -H "Host: $HOST_NAME" \
        -d 'garbage' "$BASE_URL/api/user/login")"

line=$(curl -s -i -m 10 -X POST -H "Host: $HOST_NAME" \
        -d "{\"login\": \"$ALICE\", \"password\": \"alice_pw\"}" \
        "$BASE_URL/api/user/login" | head -1 | tr -d '\r')
check "login with correct password" "HTTP/1.1 200 OK" "$line"

# Each login generates new cookie, all cookies stay valid
C1=$(login_user_cookie "$ALICE" "alice_pw")
C2=$(login_user_cookie "$ALICE" "alice_pw")
check "new cookie differs from previous" "no" \
        "$([ -n "$C1" ] && [ "$C1" = "$C2" ] && echo yes || echo no)"
check "first cookie works" 201 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "Cookie: srv_session=$C1" \
        "$BASE_URL/storage/$ALICE/c1.txt")"
check "second cookie works" 200 "$(req -H "Cookie: srv_session=$C2" \
        "$BASE_URL/storage/$ALICE/c1.txt")"

# ------------------------------------------------------------------
# Isolation of personal directories

AC="Cookie: srv_session=$ALICE_COOKIE"
BC="Cookie: srv_session=$BOB_COOKIE"

check "alice writes own file" 201 "$(printf 'alice data' | \
        req -X PUT --data-binary @- -H "$AC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"
check "alice reads own file" 200 "$(req -H "$AC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"
check "bob cannot read alice file" 403 "$(req -H "$BC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"
check "bob cannot replace alice file" 403 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$BC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"
check "bob cannot delete alice file" 403 "$(req -X DELETE -H "$BC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"
check "bob cannot create dir in alice storage" 403 "$(req -X POST \
        --data-binary '' -H "$BC" "$BASE_URL/storage/$ALICE/dir/")"
check "alice cannot write to other user dir" 403 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$AC" \
        "$BASE_URL/storage/$BOB/file.txt")"
check "alice content unchanged" "alice data" \
        "$(cat "$BASE_DIR/storage/$ALICE/secret.txt" 2>/dev/null)"

# Authorized users cannot write outside /storage/
check "authorized PUT /" 403 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$AC" "$BASE_URL/")"
check "authorized PUT /index.html" 403 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$AC" "$BASE_URL/index.html")"
check "authorized PUT /static" 403 "$(printf 'x' | \
        req -X PUT --data-binary @- -H "$AC" "$BASE_URL/static/x.css")"
check "authorized DELETE /files" 403 "$(req -X DELETE -H "$AC" \
        "$BASE_URL/files/hello.txt")"

# Reading outside /storage/ still works for authorized user
check "authorized GET /" 200 "$(req -H "$AC" "$BASE_URL/")"
check "authorized GET /static" 200 "$(req -H "$AC" \
        "$BASE_URL/static/style.css")"

check "delete own file" 204 "$(req -X DELETE -H "$AC" \
        "$BASE_URL/storage/$ALICE/secret.txt")"

finish
