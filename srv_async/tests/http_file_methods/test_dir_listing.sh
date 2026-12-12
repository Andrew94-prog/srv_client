# Tests of getting list of files and directories in own
# /storage/ via GET request with trailing '/' in target:
# html page with references for recursive listing of
# subdirectories and for downloading of files

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SUITE_NAME="dir listing"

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
# Path part of the storage urls: references in the listing
# page are absolute paths without scheme and host
SPATH="/storage/$USER_LOGIN"

# Second user for isolation checks: OTHER_COOKIE contains value
# of Cookie header field with its session cookie
OTHER_LOGIN=$(unique_login)
OTHER_USER_COOKIE=$(new_user_cookie "$OTHER_LOGIN" "$USER_PASSWORD")
if [ -z "$OTHER_USER_COOKIE" ]; then
    echo "FAIL: could not create second user for suite"
    exit 1
fi
OTHER_COOKIE="Cookie: srv_session=$OTHER_USER_COOKIE"

# ------------------------------------------------------------------
# Fixtures: directory structure with files

req -X POST --data-binary '' -H "$COOKIE" "$STORE/path1/" >/dev/null
req -X POST --data-binary '' -H "$COOKIE" "$STORE/path1/path2/" \
        >/dev/null
printf 'file2 content' | req -X POST --data-binary @- -H "$COOKIE" \
        "$STORE/path1/file2.txt" >/dev/null
printf 'nested file' | req -X POST --data-binary @- -H "$COOKIE" \
        "$STORE/path1/path2/nested.txt" >/dev/null
printf 'root file' | req -X POST --data-binary @- -H "$COOKIE" \
        "$STORE/topfile.txt" >/dev/null
req -X POST --data-binary '' -H "$COOKIE" "$STORE/empty/" >/dev/null

# ------------------------------------------------------------------
# Listing of directory with subdirectory and file

check "listing status" 200 "$(req -H "$COOKIE" "$STORE/path1/")"
resp=$(curl -s -i -H "Host: $HOST_NAME" -H "$COOKIE" \
        "$STORE/path1/")
case "$resp" in
    *"content-type: text/html"*) ct="yes" ;;
    *)                            ct="no" ;;
esac
check "listing is html page" "yes" "$ct"

body=$(curl -s -H "Host: $HOST_NAME" -H "$COOKIE" "$STORE/path1/")
case "$body" in
    *"href=\"$SPATH/path1/path2/\""*) subdir_link="yes" ;;
    *)                                subdir_link="no" ;;
esac
check "subdirectory listed with recursive reference" "yes" \
        "$subdir_link"
case "$body" in
    *">path2/</a>"*) subdir_label="yes" ;;
    *)               subdir_label="no" ;;
esac
check "subdirectory reference ends with '/'" "yes" "$subdir_label"
case "$body" in
    *"href=\"$SPATH/path1/file2.txt\""*) file_link="yes" ;;
    *)                                    file_link="no" ;;
esac
check "file listed with download reference" "yes" "$file_link"

# Recursive request by reference from the listing
check "recursive listing of subdirectory" 200 \
        "$(req -H "$COOKIE" "$STORE/path1/path2/")"
body=$(curl -s -H "Host: $HOST_NAME" -H "$COOKIE" \
        "$STORE/path1/path2/")
case "$body" in
    *"href=\"$SPATH/path1/path2/nested.txt\""*) nested_link="yes" ;;
    *)                                          nested_link="no" ;;
esac
check "nested file listed in recursive listing" "yes" "$nested_link"

# Download of file by reference from the listing
resp=$(curl -s -i -H "Host: $HOST_NAME" -H "$COOKIE" \
        "$STORE/path1/file2.txt")
case "$resp" in
    *"content-disposition: attachment"*) attach="yes" ;;
    *)                                   attach="no" ;;
esac
check "download reference sets attachment" "yes" "$attach"
case "$resp" in
    *"file2 content"*) file_content="yes" ;;
    *)                 file_content="no" ;;
esac
check "downloaded file content" "yes" "$file_content"

# ------------------------------------------------------------------
# Listing of own storage root and of empty directory

body=$(curl -s -H "Host: $HOST_NAME" -H "$COOKIE" "$STORE/")
case "$body" in
    *"href=\"$SPATH/path1/\""*) root_subdir="yes" ;;
    *)                          root_subdir="no" ;;
esac
check "own storage root lists entries" "yes" "$root_subdir"
case "$body" in
    *"href=\"$SPATH/topfile.txt\""*) root_file="yes" ;;
    *)                              root_file="no" ;;
esac
check "own storage root lists files" "yes" "$root_file"

body=$(curl -s -H "Host: $HOST_NAME" -H "$COOKIE" "$STORE/empty/")
case "$body" in
    *"<li>"*) empty_entries="yes" ;;
    *)        empty_entries="no" ;;
esac
check "empty directory has no entries" "no" "$empty_entries"

# ------------------------------------------------------------------
# Errors and access control

check "listing of missing directory" 404 \
        "$(req -H "$COOKIE" "$STORE/no_such_dir/")"
check "trailing '/' on file" 404 \
        "$(req -H "$COOKIE" "$STORE/topfile.txt/")"
check "listing without authorization" 303 \
        "$(req "$STORE/path1/")"
check "listing of other user storage" 403 \
        "$(req -H "$OTHER_COOKIE" "$STORE/path1/")"
check "listing outside storage" 404 "$(req "$BASE_URL/static/")"
check "HEAD of directory target" 404 \
        "$(req -I -H "$COOKIE" "$STORE/path1/")"

finish
