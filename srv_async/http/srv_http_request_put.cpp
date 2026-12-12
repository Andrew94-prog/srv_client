/* PUT requests: storing of received body in file with path of
 * request target, same routing as for POST requests, but with
 * standard status codes: 201 for newly created file and 204
 * for replaced one */

#include <string>

#include "srv_config.h"
#include "srv_defs.h"
#include "srv_http_msg.h"
#include "libfs/srv_fs.h"

response_ptr_t http_request_put_msg::ServeFileRequest()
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

    if (file_existed)
        return make_http_response(*this,
                HTTP_STATUS_NO_CONTENT);

    response_ptr_t resp = make_http_response(*this,
            HTTP_STATUS_CREATED);
    resp->AddHeader("Location", path);
    resp->SetBody("<p>File " + path + " created.</p>\n");

    return resp;
}

/* Requests with database access (/api/user/create, login) are
 * handled only by POST requests */
response_ptr_t http_request_put_msg::ServeApiRequest()
{
    return make_http_response(*this, HTTP_STATUS_NOT_IMPLEMENTED,
            "<p>API interface is not implemented yet.</p>\n");
}

response_ptr_t http_request_put_msg::ServeMethodRequest()
{
    /* Requests to another host are not served */
    if (!IsHostMatching())
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                "Forbidden");

    if (!IsAuthorizedRequest())
        return make_auth_redirect_response(*this);

    if (GetPath().starts_with("/api/"))
        return ServeApiRequest();

    /* Writing is allowed only for authorized user and only
     * inside own /storage/ directory */
    if (GetPath().starts_with("/storage/") &&
            is_path_in_user_storage(path, auth_login)) {
        if (TargetIsDirectory(target))
            return make_http_response(*this,
                    HTTP_STATUS_CONFLICT,
                    "<p>Directories are created by POST requests"
                    " with trailing '/' in target.</p>\n");

        return ServeFileRequest();
    } else {
        return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                "<p>Writing is allowed only inside own"
                " /storage/ directory.</p>\n");
    }
}
