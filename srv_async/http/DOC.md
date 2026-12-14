# Documentation of http layer (directory `http/`)

C++20 implementation of http message handling:

- base class of all http messages, classes of requests and responses and
  classes for each supported method (GET, HEAD, POST, PUT, DELETE, PATCH) —
  `srv_http_msg.h` (implementation is split between `srv_http_msg.cpp`,
  `srv_http_request_msg.cpp`, `srv_http_response_msg.cpp` and
  `srv_http_request_<method>.cpp` files)
- receiving and sending of http messages from/to clients —
  `srv_http_send_recv.h` / `srv_http_send_recv.cpp`
- internal string helpers shared by implementation files —
  `srv_http_msg_internal.h` / `srv_http_msg_internal.cpp`

The http layer receives raw data through `recv_from_curr_conn()` /
`send_to_curr_conn()` and cooperates with the coroutine scheduler via
`cond_swap_to_main_ctx()` (see root `DOC.md`).

# http/srv_http_msg.h

Main header of the http layer. Declares the base class of all http messages
(`http_msg`), the common class of client requests (`http_request_msg`),
request classes for each supported method, the response class
(`http_response_msg`) and the factory functions `make_http_response()`.

Also declares shared types and tables: `HTTP_STATUS` (status codes enum),
`HTTP_CRLF`, `HTTP_STATUS_TEXT` (code to reason phrase),
`MIME_TYPES` (extension to Content-Type), `header_value_t`
(`std::variant<std::string, size_t>`) and the `std::shared_ptr` aliases
`request_ptr_t` / `response_ptr_t`.

## class http_msg

Base class of all http messages (requests and responses). Stores header
fields in an unordered map with lower-cased names (case-insensitive storage
and lookup) and values of type `header_value_t`, plus the body string. Full
serialization is defined in derived classes, so `Serialize()` is pure
virtual here.

Protected data members: `headers` (map of header fields) and `body`.

### `http_msg()` — public

Parameters:
- none

Description:
Default constructor: creates an empty message without header fields and with
an empty body. Used as the base subobject of requests/responses; content is
filled later by parsing or by AddHeader/SetBody calls.

Return value: none.

### `virtual ~http_msg()` — public

Parameters:
- none

Description:
Virtual destructor (default implementation). Allows safe destruction of
derived objects through a base-class pointer; `request_ptr_t` /
`response_ptr_t` rely on this.

Return value: none.

### `void AddHeader(std::string_view name, std::string_view value)` — public

Parameters:
- `name` — name of the header field (case-insensitive)
- `value` — value of the header field as a string

Description:
Adds a header field or replaces the existing one with the same name. The
name is converted to lower case before storing, making storage and lookup
case-insensitive. The value is stored as the `std::string` alternative of
`header_value_t`. Used when parsing requests and when forming responses.

Return value: none.

### `void AddHeader(std::string_view name, size_t value)` — public

Parameters:
- `name` — name of the header field (case-insensitive)
- `value` — numeric value of the header field

Description:
Numeric overload of the header setter: same case-insensitive behavior, but
the value is stored as the `size_t` alternative of `header_value_t`. Used
for decimal headers such as `Content-Length`, letting callers read the
number back with `AsSizeT()` without re-parsing.

Return value: none.

### `bool HasHeader(std::string_view name) const` — public

Parameters:
- `name` — name of the header field to look up (case-insensitive)

Description:
Checks whether the message contains a header field with the given name. The
name is lower-cased before the lookup, matching the storage convention of
`AddHeader()`. Typically used for `Connection` in keep-alive logic and
`Content-Length` during parsing.

Return value: true if the header field is present, false otherwise.

### `header_value_t GetHeaderValue(std::string_view name) const` — public

Parameters:
- `name` — name of the header field to read (case-insensitive)

Description:
Returns the stored value of the header field. For a missing field returns a
default-constructed variant (empty string) — use `HasHeader()` to
distinguish absence. Unpack the result with `AsString()` / `AsSizeT()`.

Return value: the header value as `std::variant<std::string, size_t>`.

### `static std::string AsString(const header_value_t &value)` — public, static

Parameters:
- `value` — header value variant to unpack

Description:
Extracts the `std::string` alternative with `std::get`. Always succeeds
because the alternative is chosen when the header is added. Used for
text-valued headers (e.g. `Connection`).

Return value: the header value as `std::string`.

### `static size_t AsSizeT(const header_value_t &value)` — public, static

Parameters:
- `value` — header value variant to unpack

Description:
Extracts the `size_t` alternative with `std::get`. Always succeeds because
numeric validity is checked when the header is added (e.g.
`Content-Length` must be a decimal number).

Return value: the header value as `size_t`.

### `void SetBody(const std::string &b)` — public

Parameters:
- `b` — new content of the message body

Description:
Replaces the whole body with the given string. Note that the response class
overrides this method to add html wrapping and the `Content-Length` header;
this base implementation is a plain assignment. Used when the complete body
is known at once.

Return value: none.

### `void AppendBody(std::string_view chunk)` — public

Parameters:
- `chunk` — next portion of the body to append

Description:
Appends a chunk to the current body without replacing existing data. Used
when a request body is received in parts: the bytes that arrived together
with the header section, then the subsequent reads.

Return value: none.

### `const std::string &GetBody() const` — public

Parameters:
- none

Description:
Gives read access to the current body without copying (constant reference).

Return value: constant reference to the body string.

### `size_t GetBodySize() const` — public

Parameters:
- none

Description:
Returns the current size of the message body in bytes; used for size checks
and the `Content-Length` header.

Return value: body size in bytes.

### `virtual std::string Serialize() const = 0` — public, pure virtual

Parameters:
- none

Description:
Transforms the whole http message into a single wire-format string. Pure
virtual because the start line differs between kinds: a request line for
requests, a status line for responses — derived classes implement
`Serialize()` and reuse `SerializeHeadersAndBody()` for the rest.

Return value: the serialized message as `std::string`.

### `void SerializeHeadersAndBody(std::ostringstream &out) const` — protected

Parameters:
- `out` — output stream to append the data to

Description:
Writes the common message tail to the stream: every stored header field as
"name: value\r\n" (unordered map order; the visitor prints either the string
or the numeric alternative), then the empty line and the body. Called by
derived `Serialize()` implementations after the start line.

Return value: none.

## class http_request_msg : public http_msg

Common class of http requests received from clients. In addition to header
and body storage it holds the request line parts (method, target, version),
the parsed target (normalized path plus raw query string with decoded
parameters), the `Host` header value, the error code and the result of the
authorization check. Also implements the registry of supported http methods
(`methods_info`) used by the static factory `Create()` and by
`MethodHasBody()`, the authorization helpers `ExtractSessionCookie()` /
`AuthorizeRequest()` / `IsAuthorizedRequest()`, the target form check
`TargetIsDirectory()` and the static cache of cookie to login translations
used by `AuthorizeRequest()`.

Nested types: `query_t` (one decoded key/value parameter),
`query_iterator_t`, and `method_info_t` — per-method description with a
factory `creator` and a `has_body` flag.

Protected data members: `method`, `target`, `version`, `host`, `path`,
`query_s`, `error_code`, `query_seq` (parameters in order of appearance),
`query_map` (name to last occurrence), `auth_cookie` (session cookie from
the "Cookie" header of the request, stored even when it does not authorize
— used by the logout handler to know which session to invalidate) and
`auth_login` (login of the authorized user, empty for unauthorized
requests — resolved once by `AuthorizeRequest()` at the end of
`ParseRequestHeader()`).

Static data member: `cookie_login_cache` — `std::unordered_map` from
session cookie to login, the cache of authorization translations. A lookup
in the cache replaces the request to the database for every cookie already
known to the worker. Entries appear when a new cookie is created for a
known login (the user creation and login handlers) and when `AuthorizeRequest()`
meets a cookie for the first time; only successful translations are cached —
a cookie unknown to the database is requested again next time (and a
database error is not remembered). The logout handler removes the entry of
the invalidated cookie. Workers are separate processes, so each worker
keeps its own copy of the cache — the logout erases the entry only in the
worker serving it, and a worker that cached the translation earlier may
still authorize the logged out cookie until it restarts.

### `http_request_msg()` — public

Parameters:
- none

Description:
Default constructor: error code is HTTP_STATUS_OK, all other fields empty.
Request objects of concrete method classes are created this way by their
factories; afterwards `ParseRequestHeader()` fills in the request line,
headers and parsed target, possibly replacing the error code.

Return value: none.

### `http_request_msg(HTTP_STATUS err_code)` — public

Parameters:
- `err_code` — error code assigned to the request

Description:
Creates a request object marked erroneous from the beginning. Such an object
is not parsed further: `ServeRequest()` sees the error code and immediately
forms the error response. Used for requests that cannot be represented by a
proper method class.

Return value: none.

### `http_request_msg(HTTP_STATUS err_code, std::string_view method)` — public

Parameters:
- `err_code` — error code assigned to the request
- `method` — method name from the request line, stored for later use

Description:
Same as the previous constructor, but also stores the method name so it is
available in the object (logging, error response). In practice created by
`Create()` for a method token that is not among the supported methods.

Return value: none.

### `virtual ~http_request_msg()` — public

Parameters:
- none

Description:
Virtual destructor (default). Request objects are owned via `request_ptr_t`
held through pointers to this common base class, which requires a virtual
destructor for correct destruction of derived method classes.

Return value: none.

### `const std::string &GetMethod() const` — public

Parameters:
- none

Description:
Gives read access to the http method name ("GET", "POST", ...) as spelled
in the request line. Set during parsing or by the error constructor for
unsupported methods; used mostly for logging.

Return value: constant reference to the method name string.

### `const std::string &GetTarget() const` — public

Parameters:
- none

Description:
Gives read access to the raw request target — the part between method and
version in the request line, e.g. "/index.html?a=1". No decoding or
normalization applied; use `GetPath()` / `GetQuery()` for the parsed parts.

Return value: constant reference to the request target string.

### `const std::string &GetVersion() const` — public

Parameters:
- none

Description:
Gives read access to the http version token from the request line, e.g.
"HTTP/1.1". Participates in the keep-alive decision: without a
`Connection` header, only "HTTP/1.0" implies closing the connection.

Return value: constant reference to the version string.

### `const std::string &GetHost() const` — public

Parameters:
- none

Description:
Gives read access to the value of the `Host` header, as received (possibly
with a ":port" suffix). Used by `IsHostMatching()`; empty when the client
sent no `Host` header.

Return value: constant reference to the host string.

### `const std::string &GetPath() const` — public

Parameters:
- none

Description:
Gives read access to the request path — percent-decoded, normalized, without
the query string; always starts with '/'. This is the value used for file
serving and mime type guessing.

Return value: constant reference to the normalized path string.

### `const std::string &GetQuery() const` — public

Parameters:
- none

Description:
Gives read access to the raw query string of the target — everything after
the first '?', without the '?' itself. Decoded parameters are available to
derived classes through `GetQueryParam()`.

Return value: constant reference to the raw query string.

### `HTTP_STATUS GetErrorCode() const` — public

Parameters:
- none

Description:
Returns the error code currently assigned to the request: HTTP_STATUS_OK
while parsing succeeds; 400/411/413 from parsing problems; 405 set by
`Create()` for unsupported methods. Used by `ServeRequest()` to send an
error response instead of serving.

Return value: the error code as `HTTP_STATUS`.

### `bool IsOk() const` — public

Parameters:
- none

Description:
Tells whether the request is error-free (error code is HTTP_STATUS_OK).
Checked after `Create()`, before serving, and inside `WantKeepAlive()`
(connections are closed after error responses).

Return value: true if there is no error, false otherwise.

### `bool WantKeepAlive() const` — public

Parameters:
- none

Description:
Determines whether the client wants to keep the connection open, following
the http/1.1 rules. Any error yields false — the connection is closed after
the error response. With a `Connection` header, a case-insensitive "close"
token yields false and "keep-alive" yields true. Without the header,
everything except "HTTP/1.0" keeps the connection. Drives the serving loop
and the `Connection` header of the response.

Return value: true if the connection should be kept alive.

### `bool IsHostMatching() const` — public

Parameters:
- none

Description:
Checks that the request is addressed to this server: the host part of the
`Host` value (before ':', port ignored) must equal `SRV_CONFIG.host_name`.
The server is not a proxy — requests to another host get plug pages
(GET/HEAD) or 403. A missing `Host` counts as non-matching.

Return value: true if the host matches the configured host name.

### `void ParseRequestHeader(std::string_view buf)` — public

Parameters:
- `buf` — complete header section of the request, including the final "\r\n\r\n"

Description:
Parses the header section of a received request. First the request line
"METHOD SP request-target SP HTTP-version": malformed lines, empty parts or
a version not starting with "HTTP/" set the error to 400. Then the target
is handled by `ParseTarget()`. Remaining lines are parsed as "name: value"
fields: `host` is additionally stored in the `host` member; `content-length`
is accepted only for body-carrying methods, must be a decimal number fully
consumed by `from_chars` (else 400) and not exceed `MAX_HTTP_BODY_SIZE`
(else 413), and is stored via the numeric `AddHeader()`; other fields are
stored as strings. A body-method request without `Content-Length` gets 411.
Parsing stops at the first error, recorded in `error_code`. On success
`AuthorizeRequest()` resolves the session cookie at the end, so serving
works with the already known `auth_login`.

Return value: none — the result is in the member fields and the error code.

### `response_ptr_t ServeRequest()` — public

Parameters:
- none

Description:
Top-level serving entry point, called by `handle_one_client_request()`. For
an erroneous request immediately builds an error response with an empty
body; otherwise dispatches to the virtual `ServeMethodRequest()` overridden
by each method class. Always returns a valid response object.

Return value: shared pointer to the formed response message.

### `static request_ptr_t Create(std::string_view method)` — public, static

Parameters:
- `method` — method token extracted from the request line

Description:
Factory of request objects. Looks the method up in `methods_info`: for a
supported method the registered creator returns an object of the concrete
`http_request_<method>_msg` class. For an unknown method it logs the event
and returns a base-class object with HTTP_STATUS_METHOD_NOT_ALLOWED and the
method name stored, so serving produces a proper 405 response. Called by
`recv_http_msg()`.

Return value: request object of the corresponding class, or an error-marked
base-class object.

### `static bool MethodHasBody(std::string_view method)` — public, static

Parameters:
- `method` — method name to check

Description:
Tells from the `methods_info` registry whether the method may carry a body:
POST, PUT and PATCH — true; GET, HEAD and DELETE — false; unknown — false.
Used during parsing (require/accept `Content-Length`, receive the body) and
in the checks of `ParseRequestHeader()`.

Return value: true if the method can carry a body.

### `virtual std::string Serialize() const` — public, virtual

Parameters:
- none

Description:
Serializes the request back into wire format: request line
"method target version\r\n" plus headers and body. Used for logging of
received requests, not sent anywhere.

Return value: the serialized request as `std::string`.

### `void ParseTarget()` — protected

Parameters:
- none (operates on the stored `target` member)

Description:
Validates and splits the stored target. Only origin-form is supported — the
target must start with '/' (else 400). Split at the first '?' into `path`
and raw query string. The path is percent-decoded (400 on an invalid
escape), must not contain control characters, then normalized: "." and empty
segments dropped, ".." removes the previous segment, ".." at root is
rejected with 400 (prevents traversal above the base directory). Finally
`ParseQueryParams()` runs.

Return value: none — results in `path`, `query_s`, or the error code.

### `void ParseQueryParams()` — protected

Parameters:
- none (operates on the stored `query_s` member)

Description:
Splits the query string into pairs at '&' and the first '=' (the value may
be absent; keys and values may be empty). Key and value are percent-decoded
in query mode ('+' means a space); a pair with an invalid escape sequence
is skipped. Pairs are kept in order in `query_seq`, and `query_map[key]`
points at the last occurrence, so lookups return the last value.

Return value: none — results in `query_seq` and `query_map`.

### `bool PercentDecode(std::string_view in, bool plus_as_space, std::string &out)` — protected

Parameters:
- `in` — input string with percent-escapes
- `plus_as_space` — if true, '+' is decoded as a space; if false, kept as '+'
- `out` — output string for the decoded result

Description:
Decodes "%XX" escapes (upper- and lower-case hex digits accepted); a
truncated or non-hexadecimal escape fails the whole decoding. Ordinary
characters pass through; '+' becomes a space in query mode or stays '+'
in path mode. `out` is cleared at the start. Used for the path and query
parameters alike.

Return value: true on success, false if the input contains an invalid
escape.

### `std::string GetQueryParam(const std::string &name) const` — protected

Parameters:
- `name` — name of the query parameter, already percent-decoded

Description:
Looks the parameter up in `query_map`, which points at the last pair with
that name in `query_seq` — later occurrences override earlier ones.
Available to derived request classes for building api handlers.

Return value: decoded value of the parameter or "" if not present.

### `void SetErrorCode(HTTP_STATUS code)` — protected

Parameters:
- `code` — error code to assign to the request

Description:
Inline setter for `error_code`, callable only from the request classes
themselves: the parsing functions record 400/411/413 errors here, and
`Create()` uses the error constructor for 405. Once set, the rest of
parsing/serving reacts via `IsOk()`.

Return value: none.

### `std::string ExtractSessionCookie(std::string_view cookie_hdr)` — protected

Parameters:
- `cookie_hdr` — value of the "Cookie" header field of the request

Description:
Splits the cookie header into "name=value" pairs at ';' and extracts the
value of the session cookie (`SESSION_COOKIE_NAME`, name compared
case-insensitively). Used by `AuthorizeRequest()`.

Return value: the session cookie value or "" if it is not present.

### `void AuthorizeRequest()` — protected

Parameters:
- none (operates on the "Cookie" header, the cookie cache and the database)

Description:
Resolves the authorization of the request: extracts the session cookie
from the "Cookie" header with `ExtractSessionCookie()` and stores it in
the `auth_cookie` member (the method classes use it for the logout). The
cookie is first looked up in the static `cookie_login_cache` — a hit gives
the login without touching the database. On a miss the login is requested
via `srv_db_login_by_cookie()` (libdb) and a successful translation is
added to the cache, so the requests that follow are served from it. An
empty result (unknown cookie or database error) is not cached and leaves
`auth_login` empty — the request is unauthorized. Called once at the end
of `ParseRequestHeader()`, so every successfully parsed request is
authorized before serving starts and the method classes only read the
result.

Return value: none — the result is in the `auth_login` member.

### `bool IsAuthorizedRequest()` — protected

Parameters:
- none

Description:
Tells whether the request is authorized: `auth_login` was resolved to a
non-empty login during parsing. Used by the method classes to decide
between serving and the redirect to the authorization page.

Return value: true if the request has a valid session cookie.

### `static bool TargetIsDirectory(std::string_view target)` — protected, static

Parameters:
- `target` — raw request target from the request line

Description:
Tells the target form: a target ending with "/" in its path part (the
part before the query string) denotes a directory, anything else a file.
The parsed `path` member cannot be used for this — normalization drops
empty segments, so trailing slashes are lost during parsing and the raw
target is checked instead. Used by POST to dispatch between directory
and file creation, by PUT to reject directory targets and by GET to
dispatch the listing of a directory of the own storage.

Return value: true if the target path part ends with "/".

### `virtual response_ptr_t ServeMethodRequest()` — protected, virtual

Parameters:
- none

Description:
Serving hook invoked by `ServeRequest()` for error-free requests. The base
implementation returns a 500 response: a valid request is always represented
by a derived class overriding this method, so the base version effectively
never runs.

Return value: response for the request (base version: 500).

## class http_request_head_msg : public http_request_msg

Class of HEAD requests: the same target routing as GET, but the response
carries no body — only header fields, including `Content-Length` of the body
that GET would return. Also the base class for `http_request_get_msg`, which
reuses its file and api serving logic.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Routing of a HEAD request. For a foreign host: plug pages — "/" and
"/index.html" get an empty 200 response, anything else gets 404. For this
host: the path "/" is extended to "/index.html", "/api/" paths go to
`ServeApiRequest()`. For paths inside "/storage/" the request must be
authorized and the path must belong to the user's own directory:
unauthorized requests are redirected to "/authorization.html" (303), an
authorized user reaching outside its own directory gets 403. The rest goes
to `ServeFileRequest()`. The returned response has no body.

Return value: response without body for the HEAD request.

### `response_ptr_t ServeFileRequest()` — protected

Parameters:
- none (operates on the parsed request path)

Description:
Serves a static file: builds `SRV_CONFIG.base_dir` + path and checks it with
`file_access_ok()` (libfs). For an accessible file returns 200 and announces
the file size via `SetBodySize()` (HEAD semantics — no body is sent);
otherwise returns 404. The GET subclass reuses this method and adds the
actual content.

Return value: ready response (200 with size or 404).

### `response_ptr_t ServeApiRequest()` — protected

Parameters:
- none (operates on the parsed request path)

Description:
Plug handler for requests to the "/api/" part: always returns 501 "Not
Implemented", since the api interface is not implemented yet. GET overrides
it to add an explanatory body. Future api handlers will be dispatched here.

Return value: 501 response.

## class http_request_get_msg : public http_request_head_msg

Class of GET requests: the same routing as HEAD (inherited and reused), but
responses carry a body — the file content, the directory listing page or
the plug page text.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Routing of a GET request, mirroring the HEAD version but with bodies. For a
foreign host: "/" and "/index.html" get a 200 response with a welcome text,
any other path gets 404 with a body naming the requested page. For this
host: the path "/" is extended to "/index.html", "/api/" paths go to
`ServeApiRequest()`. For paths inside "/storage/" the request must be
authorized and the path must belong to the user's own directory (303
redirect to "/authorization.html" for unauthorized requests, 403 outside
the own directory); a target ending with "/" inside the own storage goes
to `ServeDirRequest()` — the listing of the directory, the rest goes to
`ServeFileRequest()` — so everything outside "/storage" (the site pages,
"/static") is readable without authorization.

Return value: response with body for the GET request.

### `response_ptr_t ServeFileRequest()` — private

Parameters:
- none (operates on the parsed request path)

Description:
Delegates to the HEAD implementation (access check, status code, announced
size). On 200 reads the whole file with `download_file()` (libfs, chunked
reading yielding to the scheduler) and installs it as the body via
`SetBody()`; for paths under "/storage/" adds "Content-Disposition:
attachment" with the request path as filename, forcing a download. On
failure sets an error text body instead.

Return value: response with the file content as body.

### `response_ptr_t ServeDirRequest()` — private

Parameters:
- none (operates on the parsed request path)

Description:
Builds the listing page of a directory of the user's own storage (an 'ls'
style list): for every entry returned by `list_dir()` (libfs, sorted
names) one reference is added — a subdirectory gets a reference ending
with "/" pointing at itself, so following it requests the listing of the
subdirectory recursively, and a file gets a plain reference pointing at
itself, which downloads the file (the storage file serving adds
"Content-Disposition: attachment"). The entries are wrapped into an html
list and installed with `SetBody()` (embedding into the standard html
page); the "Content-Type" header is replaced with "text/html" — the type
guessed from the request path does not fit a listing of a directory
without extension. A missing directory yields 404. Called only after the
storage authorization checks, so only the own directories can be listed;
HEAD requests do not list (they have no body and fall through to the file
serving, which answers 404 for directories).

Return value: response with the listing page as body (200 or 404).

### `response_ptr_t ServeApiRequest()` — private

Parameters:
- none (operates on the parsed request path)

Description:
Takes the 501 response built by the HEAD implementation and adds a body
stating that the API interface is not implemented yet. A placeholder for
future api handlers.

Return value: 501 response with explanatory body.

## class http_request_post_msg : public http_request_msg

Class of POST requests: handling of "/api/user/" requests (creation of new
users, login as existing ones and logout of the current session, all
without authorization), the "/api/control" plug and storing of the
received body in the file with the path of the request target and
creation of directories for targets ending with "/". Also the base class
for `http_request_put_msg`, which reuses the same routing and differs only
in response status codes.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Routing of a POST request. For a foreign host: 403 "Forbidden" — the server
is not a proxy. For this host: paths starting with "/api/" go to
`ServeApiRequest()` without an authorization check (login and user
creation must work for unauthorized clients). All other paths require
authorization: without a valid session cookie the request is redirected to
"/authorization.html" (303); an authorized user may write only inside its
own "/storage/<login>/" directory — everything else (including "/" and
"/static/") yields 403. Requests that pass are dispatched by the target
form: a target ending with "/" goes to `ServeDirRequest()`, the rest to
`ServeFileRequest()`.

Return value: response for the POST request (403 / 303 / 409 / 500 / 200
or the result of the api handlers).

### `response_ptr_t ServeFileRequest()` — protected

Parameters:
- none (operates on the parsed request path and the received body)

Description:
Stores the request body as a file. Called only after the write access
checks of `ServeMethodRequest()` succeeded, so the target is inside the
user's own directory. Builds `SRV_CONFIG.base_dir` + path and checks it
with libfs helpers. The target must not be an existing directory and the
parent directory must already exist (it is not created by the request) —
otherwise 409 "Conflict". `upload_file()` writes the body (chunked writing
yielding to the scheduler); a write failure yields 500. On success returns
200 with a body reporting the request path, whether the file was created
or replaced and the number of stored bytes.

Return value: ready response (200, 409 or 500).

### `response_ptr_t ServeDirRequest()` — protected

Parameters:
- none (operates on the parsed request path; the body is ignored)

Description:
Creates the directory requested by a target ending with "/". All missing
directories of the path are created step by step, from the top of the path
down to the target: for each segment of the normalized path the growing
directory path is checked and, when missing, created with `create_dir()`
(libfs) — already existing directories are skipped, so a request for
"/storage/<login>/path1/path2/path3/" with existing path1 creates path2
and then path3. A regular file occupying any segment of the path
(including the target itself) yields 409 "Conflict"; a failure of
`create_dir()` yields 500. On success returns 200 with a body reporting
the request path and whether the directory was created or already existed
(the call is idempotent, like mkdir -p).

Return value: ready response (200, 409 or 500).

### `response_ptr_t ServeApiRequest()` — protected

Parameters:
- none (operates on the parsed request path)

Description:
Dispatch of api requests: "/api/user/create" goes to
`ServeUserCreateRequest()`, "/api/user/login" to `ServeUserLoginRequest()`,
"/api/user/logout" to `ServeUserLogoutRequest()`, "/api/control" and
everything under it goes to `ServeControlRequest()`, any other "/api/"
path returns 501 "Not Implemented". Future api handlers will be dispatched
here.

Return value: response of the api handler or 501 response.

### `response_ptr_t ServeUserCreateRequest()` — protected

Parameters:
- none (operates on the received json body)

Description:
Handler of "/api/user/create": the body is parsed by `ParseLoginPassword()`
— a broken json yields an empty login/password pair, which
`srv_db_create_user()` (libdb) rejects with -EINVAL → 400 "invalid login or
password". A taken login yields 409 "Conflict", database errors 500. On
success `srv_db_create_cookie()` generates the session cookie and its
translation for the known login is added to `cookie_login_cache` (no
database request needed for it), then the personal directory
"/storage/<login>/" is created with `create_dir()` (libfs) — failure yields
500 — and, after all operations of creating the new user succeeded,
`srv_db_validate_user()` (libdb) marks the user record valid: until this
moment the user can not login and the cookie does not authorize (failure
of the validation yields 500). The response is 201 "Created" with a
"Set-Cookie" header (the new user is immediately authorized — the client
uses the cookie only after the response, by which time the user is
already valid) and a json body
`{"status": "created", "login": ...}` installed with `SetBodyRaw()`.

Return value: ready response (201, 400, 409 or 500).

### `response_ptr_t ServeUserLoginRequest()` — protected

Parameters:
- none (operates on the received json body)

Description:
Handler of "/api/user/login": the body is parsed by `ParseLoginPassword()`;
`srv_db_check_user_password()` (libdb) verifies the password. Any failure —
unknown login, wrong password or a broken json body (which yields an empty
login/password pair) — returns 403 "Forbidden" without details, so
responses do not reveal which logins exist. On success
`srv_db_create_cookie()` generates a new session cookie (old cookies stay
valid) and its translation for the known login is added to
`cookie_login_cache`, so the requests following the login are served from
the cache. The response is 200 with a "Set-Cookie" header and a json body
`{"status": "authorized", "login": ...}`.

Return value: ready response (200 or 403).

### `response_ptr_t ServeUserLogoutRequest()` — protected

Parameters:
- none (operates on the session cookie of the request)

Description:
Handler of "/api/user/logout": invalidates the current session — the
cookie stored in `auth_cookie` by `AuthorizeRequest()`. Without a session
cookie in the request the logout is impossible and yields 403 "Forbidden".
Otherwise `srv_db_remove_cookie()` (libdb) deletes the cookie record from
the database and the translation is erased from `cookie_login_cache`, so
requests with this cookie are unauthorized regardless of which of the two
says no first; a database failure yields 500. Removing an already unknown
cookie is not an error, so a repeated logout succeeds too. The response
is 200 with a "Set-Cookie" header carrying an empty cookie value with
"Max-Age=0" (the client forgets the session cookie) and a json body
`{"status": "logged out"}`. Only the requested session ends — other
cookies of the same user stay valid.

Return value: ready response (200, 403 or 500).

### `response_ptr_t ServeControlRequest()` — protected

Parameters:
- none

Description:
Plug handler for requests to the "/api/control" part (the target itself
and all paths under it): always returns 501 "Not Implemented" with a body
naming the /api/control requests — the control interface of the server
will be implemented in a future version. Like the user api handlers, it
is dispatched before the authorization checks of `ServeMethodRequest()`,
so the plug is available for unauthorized requests. Future control
handlers will be dispatched here.

Return value: 501 response.

### `std::pair<std::string, std::string> ParseLoginPassword(const std::string &body)` — protected

Parameters:
- `body` — request body of an /api/user/ request

Description:
Parses the body as a json object (nlohmann/json, exceptions disabled) and
extracts the string fields "login" and "password". Fails on non-json body,
non-object json or missing/non-string fields. Used by both api user
handlers; the empty pair flows into the database functions, which reject
it (create → 400, login → 403).

Return value: the (login, password) pair, or an empty pair if the body is
not valid json with both string fields.

### `std::string MakeCookieHeader(const std::string &cookie)` — protected

Parameters:
- `cookie` — session cookie value

Description:
Builds the value of the "Set-Cookie" header for an authorization session:
"srv_session=<cookie>; Path=/; HttpOnly" — the cookie is sent for all paths
and is not available to client-side scripts. Used by the user creation and
login handlers.

Return value: the header value.

## class http_request_put_msg : public http_request_post_msg

Class of PUT requests: same routing and file storing logic as POST
(inherited), but with the standard status codes for resource storage —
201 for a newly created file and 204 for a replaced one.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Routing of a PUT request. For a foreign host: 403 "Forbidden". For this
host: the authorization check comes before the api routing — an
unauthorized request is redirected to "/authorization.html" (303)
regardless of the path. An authorized user may write only inside its own
"/storage/<login>/" directory — everything else (including "/" and
"/static/") yields 403; "/api/" paths of an authorized user go to the PUT
version of `ServeApiRequest()` (501, since api requests are served only by
POST). Targets ending with "/" are rejected with 409: they denote
directories, which are created by POST requests, not by PUT. Requests
that pass go to the PUT version of `ServeFileRequest()`.

Return value: response for the PUT request (403 / 303 / 501 / 409 / 500 /
201 / 204).

### `response_ptr_t ServeFileRequest()` — private

Parameters:
- none (operates on the parsed request path and the received body)

Description:
Same validation and writing as the POST implementation (called after the
write access checks of `ServeMethodRequest()`): the target is not a
directory, the parent directory exists — else 409; `upload_file()` failure
— 500. On success with a replaced existing file returns 204 "No Content"
without body; for a newly created file returns 201 "Created" with a
"Location" header pointing at the request path and a body naming the
created file.

Return value: ready response (201, 204, 409 or 500).

### `response_ptr_t ServeApiRequest()` — private

Parameters:
- none (operates on the parsed request path)

Description:
Returns 501 "Not Implemented": requests with database access
("/api/user/create", "/api/user/login") are served only by POST requests.

Return value: 501 response.

## class http_request_delete_msg : public http_request_msg

Class of DELETE requests: removal of the file with the path of the request
target from the base directory. DELETE requests cannot carry a body, and
only regular files are removed — directories are not affected.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Routing of a DELETE request. For a foreign host: 403 "Forbidden". For this
host: the authorization check comes before the api routing — an
unauthorized request is redirected to "/authorization.html" (303)
regardless of the path. An authorized user may remove files only inside
its own "/storage/<login>/" directory — everything else (including "/"
and "/static/") yields 403; "/api/" paths of an authorized user go to
`ServeApiRequest()` (501, since api requests are served only by POST).
Requests that pass go to `ServeFileRequest()`.

Return value: response for the DELETE request (403 / 303 / 501 / 404 / 500
/ 204).

### `response_ptr_t ServeFileRequest()` — protected

Parameters:
- none (operates on the parsed request path)

Description:
Removes the file. Called only after the write access checks of
`ServeMethodRequest()` succeeded, so the target is inside the user's own
directory. Builds `SRV_CONFIG.base_dir` + path and checks it with
`file_access_ok()` (libfs). A path that is not an existing regular file
(including directories and the user directory itself) yields 404;
`remove_file()` failure yields 500. On success returns 204 "No Content"
without body.

Return value: ready response (204, 404 or 500).

### `response_ptr_t ServeApiRequest()` — protected

Parameters:
- none (operates on the parsed request path)

Description:
Plug handler for requests to the "/api/" part: returns 501 "Not
Implemented", since the api interface requires the database. Future api
handlers will be dispatched here.

Return value: 501 response.

## class http_request_patch_msg : public http_request_msg

Class of PATCH requests. The method is recognized and parsed by the common
code (including the request body), but serving is not implemented yet.

### `response_ptr_t ServeMethodRequest()` — public, override

Parameters:
- none

Description:
Plug serving of a PATCH request. Requests to another host are rejected with
403 "Forbidden". Otherwise returns 501 with a body stating that handling of
PATCH requests will be implemented in the next version (intended use:
partial modification of resources).

Return value: 403 or 501 response.

## class http_response_msg : public http_msg

Class of http responses sent to clients. Complements the base header/body
storage with a status code and its reason phrase, plus response-specific
helpers: mime type guessing, date header generation and simple html page
construction. A response is always built in the context of a request — the
constructor derives the standard headers from it.

Private data members: `status_code` (the `HTTP_STATUS` value) and
`status_text` (the reason phrase).

### `http_response_msg(const http_request_msg &req, HTTP_STATUS code)` — public

Parameters:
- `req` — the request this response answers
- `code` — http status code of the response

Description:
Main constructor: stores the code and its reason phrase from
`HTTP_STATUS_TEXT`, then forms the standard headers — "Date"
(`MakeDateHdr()`), "Server", "Connection" set by `req.WantKeepAlive()`, and
"Content-Type" guessed from the request path (`GuessMimeType()`). For 405 it
also adds an "Allow" header with all supported methods. The body is added
later with `SetBody()` / `SetBodySize()`.

Return value: none.

### `http_response_msg(const http_request_msg &req, HTTP_STATUS code, const std::string &b)` — public

Parameters:
- `req` — the request this response answers
- `code` — http status code of the response
- `b` — body content of the response

Description:
Convenience constructor delegating to the two-argument version and then
installing the given body via `SetBody()` (which also sets
`Content-Length`). The form used by `make_http_response()` and by most
serving code that answers with a text page.

Return value: none.

### `~http_response_msg()` — public

Parameters:
- none

Description:
Default destructor: nothing beyond the base-class members needs explicit
cleanup (the base destructor is virtual).

Return value: none.

### `HTTP_STATUS GetStatusCode() const` — public

Parameters:
- none

Description:
Returns the status code of the response. Used by logging of sent responses
and by the response itself (`IsOk()` checks it, `SetBody()` chooses the
wrapping mode by it).

Return value: the status code as `HTTP_STATUS`.

### `std::string GetStatusText() const` — public

Parameters:
- none

Description:
Returns the reason phrase of the status code ("OK", "Not Found", ...) taken
from `HTTP_STATUS_TEXT` at construction. Used for logging of sent responses.

Return value: the reason phrase string.

### `void SetBody(const std::string &b)` — public

Parameters:
- `b` — body content to install

Description:
Installs the body: for a successful (200) response the content is embedded
into a simple html page (`MakeSimpleHtmlPage()`, title "200 OK"); for an
error response it is used as is. Afterwards the "Content-Length" header is
set to the final body size, so serialization and the byte count agree.

Return value: none.

### `void SetBodyRaw(const std::string &b)` — public

Parameters:
- `b` — body content to install as is

Description:
Counterpart of `SetBody()` without the html page wrapping: the content is
installed unchanged and only the "Content-Length" header is added. Used by
api handlers for json bodies, where wrapping into an html page would
corrupt the content.

Return value: none.

### `void SetBodySize(std::size_t size)` — public

Parameters:
- `size` — size of the body in bytes

Description:
Sets only the "Content-Length" header without touching the (empty) body —
how HEAD responses announce the size of the resource a GET would return.

Return value: none.

### `bool IsOk() const` — public

Parameters:
- none

Description:
Tells whether the response is successful (status code is
HTTP_STATUS_OK). Used by `SetBody()` for the wrapping mode and by serving
code deciding whether to attach content to a prepared response.

Return value: true if the status code is 200.

### `std::string Serialize() const` — public, override

Parameters:
- none

Description:
Serializes the response: the status line "HTTP/1.1 <code> <text>\r\n" plus
headers and body via `SerializeHeadersAndBody()`. This string is what
`send_http_msg()` transmits and what is logged.

Return value: the serialized response as `std::string`.

### `std::string GuessMimeType(const std::string &path)` — private

Parameters:
- `path` — normalized request path to guess the type for

Description:
Chooses the "Content-Type" value for the path: "/" — text/html; "/api/…" —
application/json; otherwise the file extension (from the last '.',
lower-cased) is looked up in `MIME_TYPES`, with application/octet-stream as
the fallback for unknown or missing extensions.

Return value: the mime type string.

### `std::string MakeDateHdr()` — private

Parameters:
- none

Description:
Formats the current system time in GMT in the http date format
("Wed, 21 Nov 2026 12:34:56 GMT") with `std::put_time`; a fresh value is
generated for every response.

Return value: the formatted date string.

### `std::string MakeSimpleHtmlPage(const std::string &t, const std::string &b)` — private

Parameters:
- `t` — title of the generated page
- `b` — content placed into the `<body>` of the page

Description:
Builds a minimal valid html document: doctype, head with charset and the
given title, and the given content as the body. Used by `SetBody()` to wrap
successful responses and available for error pages.

Return value: the html page as a string.

## `response_ptr_t make_http_response(const http_request_msg &req, HTTP_STATUS code)` — free function

Parameters:
- `req` — the request this response answers
- `code` — http status code of the response

Description:
Convenience factory: constructs a bodyless response with
`std::make_shared<http_response_msg>(req, code)`; the body may be completed
later with `SetBody()`/`SetBodySize()`. All method classes build their
responses through the two `make_http_response()` overloads.

Return value: shared pointer to the created response.

## `response_ptr_t make_http_response(const http_request_msg &req, HTTP_STATUS code, const std::string &b)` — free function

Parameters:
- `req` — the request this response answers
- `code` — http status code of the response
- `b` — body content of the response

Description:
Convenience factory with a body: constructs a response and installs the
given content via `SetBody()` (which also sets `Content-Length`). Used
whenever a textual page is returned — plug pages, error explanations,
"not implemented" notices.

Return value: shared pointer to the created response.

## `response_ptr_t make_auth_redirect_response(const http_request_msg &req)` — free function

Parameters:
- `req` — the unauthorized request

Description:
Builds the standard response for unauthorized access: 303 "See Other"
with an empty body and "Location: /authorization.html" — the page with
the authorization frontend (login form and new user creation; currently
a placeholder). Declared in `srv_http_msg.h` next to the
`make_http_response()` factories, implemented in
`srv_http_response_msg.cpp`; returned by the method classes whenever
`IsAuthorizedRequest()` is false.

Return value: the redirect response.

# http/srv_http_send_recv.h

Receiving and sending of complete http messages from/to the current client,
plus the per-request handling function tying everything together.
Implementation is in `srv_http_send_recv.cpp`; functions run inside a
connection coroutine and use the connection's receive buffer and the raw
I/O helpers of the core.

## `std::shared_ptr<http_request_msg> recv_http_msg()`

Parameters:
- none

Description:
Receives one http request. The header section comes from `recv_http_hdr()`
(an empty result — the client went away, nullptr). A header section larger
than `MAX_HTTP_HDR_SZIE` yields a 431 request object. Otherwise the method
token is extracted, the object created by `Create()` and, if valid, its
headers parsed by `ParseRequestHeader()`. For a valid body-carrying method,
the `Content-Length` bytes of body are taken from the buffer leftover and
then received in portions with `CLIENT_OP_TIMEOUT`, appending each to the
body; a short receive aborts with nullptr.

Return value: request object, or nullptr if the request could not be
received completely.

## `ssize_t send_http_msg(const std::shared_ptr<http_response_msg> &resp)`

Parameters:
- `resp` — response message to send to the client

Description:
Serializes the response into a string once, then transmits it in chunks of
at most `SEND_PACKET_SIZE` bytes with `send_to_curr_conn()` under
`CLIENT_OP_TIMEOUT`, conditionally yielding to the scheduler between chunks
so other connections proceed during large transfers. A short send (timeout
or broken connection) aborts the transmission.

Return value: total number of bytes sent on success, 0 if sending failed.

## `bool handle_one_client_request()`

Parameters:
- none

Description:
Serves exactly one request-response exchange; the connection coroutine runs
this in a loop (http keep-alive). Receives the request with
`recv_http_msg()` and logs it; a failure returns false (connection
considered closed). Forms the response with `ServeRequest()` and sends it
with `send_http_msg()`; a failed send also returns false. Returns false as
well if the client asked to close (or the request had an error); otherwise
the coroutine yields to the scheduler and true is returned.

Return value: true to continue serving the connection, false to close it.

## `static std::string_view recv_http_hdr()` — internal (srv_http_send_recv.cpp)

Parameters:
- none

Description:
Receives the header section of one request into the connection's receive
buffer. Data left in the buffer after the previous request is examined
first (http pipelining); if the "\r\n\r\n" terminator is not yet there, the
leftover is compacted to the buffer start and `recv_from_curr_conn()` is
called in terminator mode without timeout. On success the buffer cursors
advance past the header section and a view of it is returned; an empty view
means the client sent nothing or receiving failed.

Return value: view of the received header section, or an empty view on
failure.

## `size_t find_http_headers_end(std::string_view buf)` — internal, anonymous namespace (srv_http_send_recv.cpp)

Parameters:
- `buf` — receive buffer contents to scan

Description:
Searches `buf` for the end of the http header section — the empty line
"\r\n\r\n" — with a single `find()`. Called by `recv_http_hdr()` for both
buffered and freshly received data.

Return value: offset just past the "\r\n\r\n" sequence, or 0 if not found.

## `std::string_view get_method_token(std::string_view buf)` — internal, anonymous namespace (srv_http_send_recv.cpp)

Parameters:
- `buf` — buffer with the beginning of the request

Description:
Extracts the first token of the request line — the method name — as
everything before the first space. If there is no space, an empty view is
returned, which `Create()` treats as an unsupported method.

Return value: view of the method token, or an empty view if not found.

# http/srv_http_msg_internal.h

Internal helpers shared between the http message implementation files; not
part of the public server interface. Also defines the `BASE_DIR` macro
(short alias for `SRV_CONFIG.base_dir`), the constant
`SESSION_COOKIE_NAME` ("srv_session" — name of the authorization session
cookie) and re-exports the `MIME_TYPES` declaration. Implementation is in
`srv_http_msg_internal.cpp`.

## `std::string to_lower(std::string_view s)`

Parameters:
- `s` — input string

Description:
Returns a copy of the input with every character converted to lower case.
Used to normalize header field names (case-insensitive handling) and file
extensions (mime type guessing). The input view is not modified.

Return value: lower-cased copy of the input string.

## `bool contains_ci(std::string_view haystack, std::string_view needle)`

Parameters:
- `haystack` — string to search in
- `needle` — substring to search for

Description:
Case-insensitive substring search: character pairs are compared lower-cased
on both sides. An empty needle or a needle longer than the haystack returns
false. Used to find the "close"/"keep-alive" tokens inside the value of the
`Connection` header.

Return value: true if `needle` occurs in `haystack` ignoring case.

## `std::string_view trim_spaces(std::string_view s)`

Parameters:
- `s` — input view to trim

Description:
Removes leading and trailing space characters by adjusting the view bounds
(`remove_prefix`/`remove_suffix`) — no copying, other whitespace untouched.
Used during request parsing to strip the optional whitespace around header
field values.

Return value: trimmed view into the same character data.
