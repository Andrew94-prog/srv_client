# Documentation of http file method tests (directory `tests/http_file_methods/`)

Black-box tests of the http layer with curl: file serving for all
methods under the user authorization rules and large bodies. The checks
were used during development of POST/PUT/DELETE file handling and of the
core fixes, and are kept here as regression tests.

Running:

- `make` / `make test` — all suites (via `run_tests.sh`, which starts
  its own server instance on port 18080)
- `make file_methods`, `make post_request`, `make api_user`,
  `make dir_listing`, `make api_control`, `make storage_restrict`,
  `make large_bodies` — one suite
- `./test_*.sh` — a single suite by hand against the development
  server on `http://127.0.0.1:8080` (base dir defaults to `../../public`)

Files:

- `run_tests.sh` — runner: builds the server if needed, prepares a
  temporary run directory with its own `srv.config` (port 18080,
  `num_workers` 4), fixture base dir (`index.html`, `authorization.html`,
  `files/hello.txt`, `static/style.css`, empty `storage/`) and log file,
  starts/stops the server, exports `BASE_URL`, `HOST_NAME`, `BASE_DIR`,
  `SRV_PID` and `NUM_WORKERS` for the suites. On failure keeps the run
  directory and prints the path
- `common.sh` — shared helpers: `req()` (curl wrapper printing the
  status code with the configured `Host` header), `check()` /
  `check_ge()` (expected vs actual comparison with PASS/FAIL report and
  counters), `finish()` (suite summary and exit code),
  `unique_login()` (login unique for one run — users are stored in the
  database permanently), `new_user_cookie()` (creates a user via
  /api/user/create and prints its session cookie), `login_user_cookie()`
  (login via /api/user/login) and `cookie_hdr()`. Also holds the
  standalone defaults for `BASE_URL`, `HOST_NAME` and `BASE_DIR`
- `test_file_methods.sh` — functional tests on behalf of an authorized
  user (created via the api at the start): GET/HEAD reading of
  pre-existing files (200/404), unauthorized requests in /storage/
  redirected (303), PUT create/replace (201 with `Location` header and
  reason-phrase check / 204) with content verification on disk, PUT with
  trailing '/' rejected with 409 (directories are created by POST
  requests), POST create/replace (200, the body must report created or
  replaced), DELETE (204, repeated 404), error paths inside the own
  directory (409 for directory target and missing parent directory,
  404 for directory deletion), routing (api GET yields 501 with reason
  phrase, anonymous PUT/DELETE to /api/ are redirected 303 since
  writing methods require authorization before the api routing,
  authorized ones yield 501; 403 for a foreign `Host` with reason
  phrase — also regression tests for the `HTTP_STATUS_TEXT`
  out-of-bounds fix) and two requests on one keep-alive connection
- `test_post_request.sh` — tests of POST requests only: unknown
  /api/user/ path yields 501 (the /api/user/ operations are covered by
  test_api_user.sh, the /api/control plug by test_api_control.sh),
  storing of
  files (created/replaced reporting with content verification on disk;
  unauthorized 303, other users' storage and paths outside /storage
  403) and creation of directories for targets ending with '/' — the
  main focus: all missing directories of a deep path are created step
  by step and verified on disk one by one, a partially existing path
  adds only the missing parts while the existing ones stay untouched,
  repeated request reports "already exists" (as does the own storage
  root), a regular file at the target or in the middle of the path
  yields 409, a query string in the target does not break the
  directory detection, and a file can be stored inside the created
  directories afterwards
- `test_dir_listing.sh` — tests of getting the list of files and
  directories in own /storage/ via GET requests with trailing '/' in
  the target: the listing is an html page (Content-Type text/html)
  with a reference per entry — subdirectories with trailing '/' for
  the recursive listing (following such a reference lists the
  subdirectory), files with a plain reference (following it downloads
  the file: "Content-Disposition: attachment" and the file content);
  the own storage root and empty directories are listed too (empty
  one without entries); errors and access control: missing directory
  and a file target with trailing '/' yield 404, unauthorized requests
  are redirected (303), the storage of another user yields 403,
  directories outside /storage/ are not listed (404) and HEAD requests
  do not list (404)
- `test_api_user.sh` — tests of the /api/user/ requests: creation of
  a new user (201 "Created" with Set-Cookie, the personal
  /storage/<login>/ directory appears on disk and the new user can
  login immediately, which proves that the user record was marked
  valid after all operations of the creation succeeded; taken login
  yields 409, invalid login, empty password and broken json yield 400),
  login as an existing user (correct password yields 200 with a new
  Set-Cookie; wrong password, unknown user and broken json body all
  yield 403 without details; every login generates a new cookie and
  all previous cookies keep authorizing requests to the personal
  storage) and logout of the current session (200 with a "Set-Cookie"
  header clearing the cookie on the client via Max-Age=0 and a json
  body; the request with the logged out cookie sent on the same
  connection is unauthorized, proving the invalidation in the database
  and in the cookie cache of the worker; other sessions of the same
  user survive; logout without a session cookie yields 403)
- `test_api_control.sh` — tests of the /api/control plug in POST
  requests: the plug replies 501 "Not Implemented" with a body naming
  the /api/control requests and is available for unauthorized requests
  and for authorized users alike; it covers the target itself, targets
  with trailing '/', sub-paths and query strings; a sibling path
  sharing the prefix (/api/controlfoo) gets the generic api response,
  not the plug; other methods follow their own routing: GET/HEAD yield
  501, unauthorized PUT/DELETE are redirected (303), authorized ones
  yield 501
- `test_storage_restrict.sh` — modification policy on behalf of an
  authorized user: writes allowed inside the own /storage/<login>/
  directory, unauthorized requests redirected (303) and storing nothing,
  writes forbidden (403) for `/`, `/index.html`, `/static/…`,
  `/files/…`, bare `/storage` and other users' directories; md5 sums of
  the protected files are compared before and after the attempts
- `test_large_bodies.sh` — regression tests for the fixed SIGIO
  deadlock, all transfers on behalf of an authorized user: repeated
  1 MiB uploads, 6 MiB PUT/POST (the size that hanged the server before
  the fix) with md5 verification of the stored content, 6 MiB download,
  four concurrent 3 MiB upload/download pairs and a check that all
  worker processes are alive afterwards (when started by the runner)

Note: users created by the suites remain in the database (there is no
user removal api) — unique logins per run avoid collisions. MySQL must
be running.
