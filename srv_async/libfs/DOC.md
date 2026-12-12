# Documentation of file-system library (directory `libfs/`)

Helpers for working with files and directories of the server's base
directory: access checks, size queries and block-wise reading/writing of
file content that cooperates with the coroutine scheduler. Implementation
is in `srv_fs.cpp` (uses `std::filesystem` and file streams).

# libfs/srv_fs.h

Interface of the file-system helper library, used by the http layer when
serving static files (HEAD/GET), handling uploads (POST/PUT), deletions
(DELETE), creating directories of new users, checking that a request
path belongs to the personal storage of a user and listing directories
(GET directory listings). All functions operate on absolute paths (or
normalized request paths for the storage check) — callers build them as
`SRV_CONFIG.base_dir` + request path.

## `bool dir_access_ok(const std::string &dpath)`

Parameters:
- `dpath` — absolute path of the directory to check

Description:
Checks that the path exists, is a directory and can be iterated by this
process: `std::filesystem::exists()` / `is_directory()` plus construction of
a `filesystem::directory_iterator`, all with error codes (no exceptions).
Any failure, including permissions, yields false.

Return value: true if the directory exists and is accessible, false
otherwise.

## `bool file_access_ok(const std::string &fpath)`

Parameters:
- `fpath` — absolute path of the file to check

Description:
Checks with `std::filesystem::exists()` / `is_regular_file()` that the path
is an existing regular file; used by file serving to choose between 200 and
404. Permission problems are not detected here — an unreadable file still
passes and fails later at open time.

Return value: true if the path is an existing regular file, false
otherwise.

## `size_t file_size(const std::string &fpath)`

Parameters:
- `fpath` — absolute path of the file

Description:
Returns the file size via `std::filesystem::file_size()` with an error code;
on any error returns 0 instead of throwing. Used for the `Content-Length`
of HEAD responses; a 0 result is ambiguous with a genuinely empty file,
which is acceptable for serving.

Return value: file size in bytes, or 0 if the size could not be determined.

## `std::string download_file(const std::string &fpath)`

Parameters:
- `fpath` — absolute path of the file to read

Description:
Reads the whole file into a string: opens it in binary mode, determines the
size by seeking to the end, pre-sizes the result and reads sequentially in
blocks of at most `FS_ACCESS_BLOCK_SIZE` (5 MiB), yielding to the scheduler
after each block so other connections keep being served. Used by GET file
serving to build the response body.

Return value: file content as a string, or "" if the file cannot be opened.

## `int upload_file(const std::string &fpath, const std::string &content)`

Parameters:
- `fpath` — absolute path of the file to write
- `content` — full content to write into the file

Description:
Writes the content into the file (created or truncated, binary mode) in
blocks of at most `FS_ACCESS_BLOCK_SIZE`, yielding to the scheduler after
each block — the counterpart of the chunked reading in `download_file()`.
Used by POST/PUT request handling to store the request body as a file.

Return value: 0 on success, -1 if the file cannot be opened for writing.

## `int remove_file(const std::string &fpath)`

Parameters:
- `fpath` — absolute path of the file to remove

Description:
Deletes the file via `std::filesystem::remove()` with an error code (no
exceptions). Used by DELETE request handling. Removal of directories is not
supported: `remove()` on a non-empty directory fails, and the http layer
calls this function only for paths checked by `file_access_ok()` — callers
are expected to do the same check. A single unlink needs no block-wise
cooperation with the scheduler.

Return value: 0 on success, -1 if nothing was removed (no such file) or
the removal failed.

## `int create_dir(const std::string &dpath)`

Parameters:
- `dpath` — absolute path of the directory to create

Description:
Creates one directory with `std::filesystem::create_directory()` (with
error code, no exceptions) — the parent directory must already exist. An
already existing directory is not an error, so the call is idempotent.
Used when creating a new user to make its personal `/storage/<login>/`
directory.

Return value: 0 on success (including already existing directory), -1 if
the directory could not be created.

## `bool is_path_in_user_storage(const std::string &path, const std::string &login)`

Parameters:
- `path` — normalized request path
- `login` — login of the authorized user

Description:
Checks that the path belongs to the user's personal storage: equals
"/storage/<login>" or starts with "/storage/<login>/". The strict prefix
with the trailing slash prevents matching of sibling logins that share a
prefix (e.g. "alice" and "alice2"). Used by the http method classes in
their write and read access checks.

Return value: true if the path is the user's own directory or inside it.

## `std::vector<std::string> list_dir(const std::string &dpath)`

Parameters:
- `dpath` — absolute path of the directory to list

Description:
Collects the names of all entries (files and subdirectories) of the
directory with `std::filesystem::directory_iterator`, using the error
code overloads of construction and increment (no exceptions — a
concurrent removal of the directory ends the iteration early instead of
terminating the worker). After each entry `cond_swap_to_main_ctx()` is
called, so listing of a huge directory cooperates with the scheduler
like the chunked file reading/writing does. The result is sorted by
name, giving a stable order for the html listing page. Used by the GET
directory listing of the http layer; the caller distinguishes files and
subdirectories with `file_access_ok()` / `dir_access_ok()`.

Return value: sorted entry names, or an empty vector if the path is not
an accessible directory (the caller checks the directory first).
