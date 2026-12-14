/* POST requests: handling of /api/user/ requests (creation of
 * new users and login as existing ones) and storing of received
 * body in file with path of request target. Also base class for
 * PUT requests, which use the same routing and differ in
 * response status codes */

#include <cerrno>
#include <string>

#include <nlohmann/json.hpp>

#include "srv_config.h"
#include "srv_defs.h"
#include "srv_http_msg.h"
#include "srv_http_msg_internal.h"
#include "libdb/srv_db.h"
#include "libfs/srv_fs.h"

using json = nlohmann::json;

/* Parse json object with login and password from request body.
 * Returns false if body is not valid json with both fields */
std::pair<std::string, std::string>
http_request_post_msg::ParseLoginPassword(const std::string &body)
{
    json data = json::parse(body, nullptr, false);

    if (data.is_discarded() || !data.is_object() ||
            !data.contains("login") || !data.contains("password") ||
            !data["login"].is_string() || !data["password"].is_string())
        return {};
    else
        return {data["login"], data["password"]};
}

/* Value of Set-Cookie header for authorization session */
std::string http_request_post_msg::MakeCookieHeader(const std::string &cookie)
{
    return SESSION_COOKIE_NAME + "=" + cookie + "; Path=/; HttpOnly";
}

response_ptr_t http_request_post_msg::ServeUserCreateRequest()
{
    auto [login, password] = ParseLoginPassword(GetBody());

    int ret = srv_db_create_user(login, password);
    if (ret == -EINVAL)
        return make_http_response(*this, HTTP_STATUS_BAD_REQUEST,
                R"({"error": "invalid login or password"})");
    if (ret == -EEXIST)
        return make_http_response(*this, HTTP_STATUS_CONFLICT,
                R"({"error": "user already exists"})");
    if (ret != 0)
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "database error"})");

    std::string cookie = srv_db_create_cookie(login);
    if (cookie.empty())
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "database error"})");

    /* Directory of new user for personal files */
    if (create_dir(std::string(BASE_DIR) + "/storage/" + login)) {
        LOG(LOG_ERROR, "could not create directory for user %s\n",
                login.c_str());
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "could not create user directory"})");
    }

    /* User can login and authorize only after all operations
     * of creating of new user succeeded */
    if (srv_db_validate_user(login)) {
        LOG(LOG_ERROR, "could not validate user %s\n",
                login.c_str());
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "database error"})");
    }

    /* Cookie is created for known login, add translation to cache */
    cookie_login_cache[cookie] = login;

    /* New user is immediately authorized by generated cookie */
    response_ptr_t resp = make_http_response(*this,
            HTTP_STATUS_CREATED);

    resp->AddHeader("Set-Cookie", MakeCookieHeader(cookie));
    resp->SetBodyRaw(json{{"status", "created"}, {"login", login}}.dump());

    return resp;
}

response_ptr_t http_request_post_msg::ServeUserLoginRequest()
{
    auto [login, password] = ParseLoginPassword(GetBody());
    int ret = srv_db_check_user_password(login, password);

    /* Failed authorization always returns forbidden, without
     * details why it failed */
    if (ret != 0)
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                R"({"error": "authorization failed"})");

    std::string cookie = srv_db_create_cookie(login);
    if (cookie.empty())
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "database error"})");

    /* Cookie is created for known login, add translation to cache */
    cookie_login_cache[cookie] = login;

    response_ptr_t resp = make_http_response(*this, HTTP_STATUS_OK);

    resp->AddHeader("Set-Cookie", MakeCookieHeader(cookie));
    resp->SetBodyRaw(json{{"status", "authorized"},
            {"login", login}}.dump());

    return resp;
}

response_ptr_t http_request_post_msg::ServeUserLogoutRequest()
{
    if (auth_cookie.empty())
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                R"({"error": "no active session"})");

    if (srv_db_remove_cookie(auth_cookie))
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                R"({"error": "database error"})");

    cookie_login_cache.erase(auth_cookie);

    response_ptr_t resp = make_http_response(*this, HTTP_STATUS_OK);
    resp->AddHeader("Set-Cookie",
            SESSION_COOKIE_NAME + "=; Path=/; HttpOnly; Max-Age=0");
    resp->SetBodyRaw(json{{"status", "logged out"}}.dump());

    return resp;
}

response_ptr_t http_request_post_msg::ServeControlRequest()
{
    return make_http_response(*this, HTTP_STATUS_NOT_IMPLEMENTED,
            "<p>Handling of /api/control requests is not implemented"
            " yet.</p>\n");
}

response_ptr_t http_request_post_msg::ServeFileRequest()
{
    std::string full_path = SRV_CONFIG.base_dir + path;

    /* Request target must not be a directory */
    if (dir_access_ok(full_path))
        return make_http_response(*this, HTTP_STATUS_CONFLICT,
                "<p>Requested path is a directory.</p>\n");

    /* Directory for storing of file must already exist,
     * it is not created by request */
    std::string parent_dir = full_path.substr(0,
            full_path.rfind('/'));
    if (!dir_access_ok(parent_dir))
        return make_http_response(*this, HTTP_STATUS_CONFLICT,
                "<p>Directory for file does not exist.</p>\n");

    bool file_existed = file_access_ok(full_path);

    if (upload_file(full_path, GetBody())) {
        LOG(LOG_ERROR, "could not store file %s\n",
                full_path.c_str());
        return make_http_response(*this,
                HTTP_STATUS_INTERNAL_SERVER_ERROR,
                "<p>Error while storing file.</p>\n");
    }

    return make_http_response(*this, HTTP_STATUS_OK,
            "<p>File " + path +
            (file_existed ? " replaced, " : " created, ") +
            std::to_string(GetBodySize()) + " bytes stored.</p>\n");
}

response_ptr_t http_request_post_msg::ServeDirRequest()
{
    std::string full_path = SRV_CONFIG.base_dir + path;

    /* All missing directories of target path are created step
     * by step, from the top of the path to the target.
     * Already existing directories are skipped */
    bool dir_existed = dir_access_ok(full_path);
    std::string cur_dir(SRV_CONFIG.base_dir);
    size_t pos = 1;

    while (pos <= path.size()) {
        size_t next = path.find('/', pos);
        std::string_view seg(path.data() + pos,
                (next == std::string_view::npos ?
                path.size() : next) - pos);

        if (!seg.empty()) {
            cur_dir += '/';
            cur_dir.append(seg);

            /* Regular file in the middle of the path can
             * not be a directory */
            if (file_access_ok(cur_dir))
                return make_http_response(*this,
                        HTTP_STATUS_CONFLICT,
                        "<p>Requested path is occupied"
                        " by a file.</p>\n");

            if (create_dir(cur_dir)) {
                LOG(LOG_ERROR, "could not create directory %s\n",
                        cur_dir.c_str());
                return make_http_response(*this,
                        HTTP_STATUS_INTERNAL_SERVER_ERROR,
                        "<p>Error while creating directory.</p>\n");
            }
        }

        if (next == std::string_view::npos)
            break;
        pos = next + 1;
    }

    return make_http_response(*this, HTTP_STATUS_OK,
            "<p>Directory " + path +
            (dir_existed ? " already exists." : " created.") +
            "</p>\n");
}

response_ptr_t http_request_post_msg::ServeApiRequest()
{
    if (GetPath() == "/api/user/create")
        return ServeUserCreateRequest();
    if (GetPath() == "/api/user/login")
        return ServeUserLoginRequest();
    if (GetPath() == "/api/user/logout")
        return ServeUserLogoutRequest();
    if (GetPath() == "/api/control" ||
            GetPath().starts_with("/api/control/"))
        return ServeControlRequest();

    return make_http_response(*this, HTTP_STATUS_NOT_IMPLEMENTED,
            "<p>API interface is not implemented yet.</p>\n");
}

response_ptr_t http_request_post_msg::ServeMethodRequest()
{
    /* Requests to another host are not served */
    if (!IsHostMatching())
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                "Forbidden");

    if (GetPath().starts_with("/api/"))
        return ServeApiRequest();

    if (!IsAuthorizedRequest())
        return make_auth_redirect_response(*this);

    /* Writing is allowed only for authorized user and only
     * inside own /storage/ directory */
    if (GetPath().starts_with("/storage/") &&
            is_path_in_user_storage(path, auth_login)) {
        if (TargetIsDirectory(target))
            return ServeDirRequest();

        return ServeFileRequest();
    } else {
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                "<p>Writing is allowed only inside own"
                " /storage/ directory.</p>\n");
    }
}
