# Documentation of database library (directory `libdb/`)

Interface between the server and the MySQL database: opening of the
connection at worker startup, storage of users with salted password
hashes and of session cookies for authorization. Implementation is in
`srv_db.cpp` and uses MySQL Connector/C++ (prepared statements, so user
input is never concatenated into sql text).

# libdb/srv_db.h

Interface between the server and the mysql database. The function
`open_srv_db()` has C linkage and is callable from both C and C++
sources (it is called from the C core in `srv_routines.c`); the
connection object `db_conn` and the user/cookie functions are usable
only from C++ sources (the declarations are guarded by
`#ifdef __cplusplus`).

Declared global variable:
- `db_conn` — `std::unique_ptr<sql::Connection>`, the connection with the
  mysql database; valid only after a successful call of `open_srv_db()`,
  reset to null on failure

Tables created by `open_srv_db()` (both `CREATE TABLE IF NOT EXISTS`):
- `users` — one record per user: `login` (VARCHAR(64), primary key — the
  fast-access key), `salt` (CHAR(32), random hex), `password_hash`
  (CHAR(64), salted sha-256 of the password in hex), `valid` (BOOLEAN,
  false until all operations of user creation on the server succeeded —
  invalid users can not login and their cookies do not authorize), 
  `created_at`
- `user_cookies` — session cookies: `cookie` (CHAR(32), primary key —
  fast search of the login by cookie), `login`, `created_at`, index on
  `login` (fast search of all cookies belonging to one user)

Password hashing uses the mysql function SHA2: the hash is
`SHA2(CONCAT(salt, password), 256)`, computed by a prepared statement
`SELECT SHA2(CONCAT(?, ?), 256)` — no crypto library is needed in the
server itself, the password travels only to the local database.

## `int open_srv_db(void)`

Parameters:
- none

Description:
Establishes the connection between a worker process and the mysql database
using `SRV_CONFIG` settings: `db_socket` as the endpoint, `db_user` /
`db_password` as credentials; the connection is stored in the global
`db_conn`. Then verifies that the database `db_name` is actually usable:
"USE <db_name>" (exists), "SHOW TABLES" (read access) and a create/insert/
drop cycle on a temporary table (modification access) — without touching
existing data — and creates the `users` / `user_cookies` tables if they do
not exist yet. For a `users` table created before the `valid` field the
column is added by `ALTER TABLE ... ADD COLUMN` — the "duplicate column"
mysql error 1060 of a repeated migration is ignored. An sql::SQLException
is caught here: it is logged with the
mysql error code and SQLState, `db_conn` is reset and an error is returned
(the caller terminates the worker). Called once at the start of
`handle_connections_routine()` in every worker.

Return value: 0 on success, -ECONNREFUSED if the connection or any of the
access checks failed.

## `int srv_db_create_user(const std::string &login, const std::string &password)`

Parameters:
- `login` — login of the new user, also used as directory name in
  /storage/
- `password` — plain password of the new user

Description:
Creates a new user: validates login and password (see below), generates a
random 16-byte salt as hex string, computes the salted sha-256 hash of the
password via mysql and inserts the record into `users` with `valid` set to
false — the user can not login until `srv_db_validate_user()` marks the
record valid after all other operations of user creation succeeded. The
insert of a
login that already exists fails with mysql error 1062 (duplicate primary
key), which is reported as -EEXIST. The session cookie is generated
separately by the caller via `srv_db_create_cookie()`, and the directory
`/storage/<login>/` is created by the http layer, not here.
Login validation: latin letters, digits, '_' and '-', 1-64 characters
(safe as a database key and as a directory name — traversal with '/' or
'..' is impossible); password: 1-256 characters.

Return value: 0 on success, -EINVAL if login or password is invalid,
-EEXIST if the login is already taken, -EIO on database failure.

## `int srv_db_validate_user(const std::string &login)`

Parameters:
- `login` — login of the user to validate

Description:
Second phase of user creation: sets `valid` of the user record to true with
a prepared `UPDATE`, completing the creation — from this moment the user
can login and existing cookies of the user authorize. Called by the http
layer after all operations of creating the new user on the server
succeeded (the record insert and the personal directory); a user whose
creation was interrupted in between stays invalid and has no access. An
update that matches no row (login not found) is reported as -ENOENT.

Return value: 0 on success, -EINVAL if the login is invalid, -ENOENT if
there is no such user, -EIO on database failure.

## `int srv_db_check_user_password(const std::string &login, const std::string &password)`

Parameters:
- `login` — login of the user trying to authorize
- `password` — plain password entered by the user

Description:
Authorization check of an existing user: fetches `salt`,
`password_hash` and `valid` of the login from `users` with a prepared
statement, computes the hash of the entered password with the same salt
and compares the two hashes. The check succeeds only if the password
matches and the user is valid (`valid` is true — set by
`srv_db_validate_user()` after user creation completed). Callers do not
distinguish "no such user", "wrong password" and "invalid user" in
responses (all yield 403), the separation exists only for logging.

Return value: 0 if the password matches and the user is valid, -ENOENT if
the login is not found, -EACCES if the password does not match, the user
is invalid or input is invalid, -EIO on database failure.

## `std::string srv_db_create_cookie(const std::string &login)`

Parameters:
- `login` — login of the user for which a new session cookie is created

Description:
Generates a new session cookie — 16 random bytes as 32-character hex
string — and inserts the (cookie, login) record into `user_cookies`.
Every login of a user creates a new cookie; old cookies are not
invalidated, so a user can be authorized from several clients at once
(all cookies of a user are found fast through the index on `login`).

Return value: the generated cookie string, or "" on failure (invalid
login or database error).

## `std::string srv_db_login_by_cookie(const std::string &cookie)`

Parameters:
- `cookie` — session cookie from the Cookie header of a request

Description:
Fast lookup of the login matching the cookie: a prepared select joining
`user_cookies` (by its primary key) with `users`, returning the login only
when the user is valid (`valid` is true) — a cookie of an invalid user
does not authorize. Used by the http layer on every request that requires
authorization (`http_request_msg::AuthorizeRequest()`).
A cookie longer than 32 characters is rejected without a query.

Return value: the login of the valid user owning the cookie, or "" if
there is no such cookie, the user is invalid (unauthorized request) or on
database failure.

## `int srv_db_remove_cookie(const std::string &cookie)`

Parameters:
- `cookie` — session cookie to invalidate

Description:
Deletes the (cookie, login) record of the cookie from `user_cookies`,
ending the session — `srv_db_login_by_cookie()` no longer finds the login
for it. Removing an unknown or already removed cookie is not an error
(the delete simply affects no rows): logout is idempotent. Used by the
/api/user/logout handler, which additionally removes the translation
from the cookie cache of the worker.

Return value: 0 on success (including nothing to remove), -EINVAL if the
cookie is empty, -EIO on database failure.
