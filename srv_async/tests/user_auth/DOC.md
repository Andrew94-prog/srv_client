# Documentation of user authorization tests (directory `tests/user_auth/`)

Black-box tests of the multi-user authorization with curl: anonymous
access rules, creation of users via `/api/user/create`, login via
`/api/user/login` with password checking, authorization by session
cookie and isolation of personal `/storage/<login>/` directories.

Running:

- `make` / `make test` — the suite (via `run_tests.sh`, which starts
  its own server instance on port 18081)
- `./test_user_auth.sh` — the suite by hand against the development
  server on `http://127.0.0.1:8080` (base dir defaults to `../../public`)

Files:

- `run_tests.sh` — runner, same structure as in `http_file_methods/`:
  builds the server if needed, prepares a temporary run directory with
  own `srv.config` and fixtures, starts/stops the server, exports
  `BASE_URL`, `HOST_NAME`, `BASE_DIR`, `SRV_PID`, `NUM_WORKERS`. On
  failure keeps the run directory and prints the path
- `common.sh` — shared helpers (same as in `http_file_methods/`):
  `req()`, `check()` / `check_ge()` / `finish()`, `unique_login()`
  (login unique for one run — users are stored in the database
  permanently), `new_user_cookie()` (creates a user via the api and
  prints its session cookie), `login_user_cookie()` (login via the api)
  and `cookie_hdr()` (value of the Cookie header field)
- `test_user_auth.sh` — the suite:
  - anonymous access: GET of the site pages and /static works without
    authorization; the /storage directory itself is not served (404 —
    the authorization check applies only to paths inside it), while
    GET of paths inside /storage redirects (303) to
    /authorization.html — also with an unknown cookie value; the
    redirect target is checked by the Location header
  - user creation: 201 with Set-Cookie, the personal
    /storage/<login>/ directory appears, taken login yields 409,
    invalid login (path traversal characters), empty password and
    broken json yield 400; only POST serves /api/user/ requests —
    GET yields 501, PUT/DELETE require authorization before the api
    routing, so anonymous requests yield 303 and authorized ones 501
  - login: wrong password, unknown user and broken json body all
    yield 403 (failed authorization returns no details), correct
    password yields 200, every login generates a new cookie
    while old cookies stay valid
  - isolation: alice can write and read only inside her own directory,
    bob cannot read, replace or delete her files and cannot create
    directories in her storage, alice cannot write into bob's directory;
    authorized users cannot write outside /storage/ (/, /index.html,
    /static, /files → 403) but keep read access there. Creation of
    directories via POST targets with trailing '/' follows the same
    rules: unauthorized requests are redirected (303), other users'
    storage is forbidden (403)

Note: users created by the tests remain in the database (there is no
user removal api) — unique logins per run avoid collisions. MySQL must
be running.
