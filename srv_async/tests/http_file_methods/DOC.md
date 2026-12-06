# Documentation of http file method tests (directory `tests/http_file_methods/`)

Black-box tests of the http layer with curl: file serving for all
methods under the user authorization rules and large bodies. The checks
were used during development of POST/PUT/DELETE file handling and of the
core fixes, and are kept here as regression tests.

Running:

- `make` / `make test` — all suites (via `run_tests.sh`, which starts
  its own server instance on port 18080)
- `make file_methods`, `make storage_restrict`, `make large_bodies` —
  one suite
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
  reason-phrase check / 204) with content verification on disk, POST
  create/replace (200, the body must report created or replaced),
  DELETE (204, repeated 404), error paths inside the own directory
  (409 for directory target and missing parent directory, 404 for
  directory deletion), routing (api GET yields 501 with reason phrase,
  anonymous PUT/DELETE to /api/ are redirected 303 since writing methods
  require authorization before the api routing, authorized ones yield
  501; 403 for a foreign `Host` with reason phrase — also regression
  tests for the `HTTP_STATUS_TEXT` out-of-bounds fix) and two requests
  on one keep-alive connection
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
