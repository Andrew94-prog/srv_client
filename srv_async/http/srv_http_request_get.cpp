/* GET requests: routing of request target to usage scenarios:
 * main page, static file, file download, api request */

#include <memory>
#include <sstream>
#include <string>
#include <string_view>
#include <iostream>

#include "srv_config.h"
#include "srv_http_msg.h"
#include "srv_http_msg_internal.h"
#include "libfs/srv_fs.h"

response_ptr_t http_request_get_msg::ServeFileRequest()
{
    response_ptr_t resp = http_request_head_msg::ServeFileRequest();
    if (resp->IsOk()) {
        std::string full_path = SRV_CONFIG.base_dir + path;

        resp->SetBody(download_file(full_path));

        if (path.starts_with("/storage/"))
            resp->AddHeader("Content-Disposition",
                        "attachment; filename=\"" +
                        path + "\"");
    } else {
        resp->SetBody("Error while serving file request");
    }

    return resp;
}

response_ptr_t http_request_get_msg::ServeDirRequest()
{
    std::string full_path = SRV_CONFIG.base_dir + path;

    if (!dir_access_ok(full_path))
        return make_http_response(*this, HTTP_STATUS_NOT_FOUND,
                "<p>Requested directory does not exist.</p>\n");

    std::ostringstream out;

    out << "<h1>Contents of " << path << "</h1>\n<ul>\n";

    for (const std::string &name : list_dir(full_path)) {
        if (dir_access_ok(full_path + '/' + name))
            out << "<li><a href=\"" << path << '/' << name
                << "/\">" << name << "/</a></li>\n";
        else
            out << "<li><a href=\"" << path << '/' << name
                << "\">" << name << "</a></li>\n";
    }
    out << "</ul>\n";

    response_ptr_t resp = make_http_response(*this, HTTP_STATUS_OK);

    resp->SetBody(out.str());
    /* Guessed by extension content type does not fit the
     * listing page of directory without extension */
    resp->AddHeader("Content-Type", MIME_TYPES.at(".html"));

    return resp;
}

response_ptr_t http_request_get_msg::ServeApiRequest()
{
    response_ptr_t resp = http_request_head_msg::ServeApiRequest();

    resp->SetBody("API interface is not impelemented");

    return resp;
}

response_ptr_t http_request_get_msg::ServeMethodRequest()
{
    if (!IsHostMatching()) {
        if (GetPath() == "/" || GetPath() == "/index.html") {
            return make_http_response(*this, HTTP_STATUS_OK,
                "<h1>Welcome to coroutine-based async server!</h1>\n"
                "<p>This is the server's main page plug.</p>\n");
        } else {
            return make_http_response(*this, HTTP_STATUS_NOT_FOUND,
                        "<p>Requested page: " + GetPath() + "</p>\n");
        }
    }

    if (GetPath() == "/")
        path += "index.html";

    if (GetPath().starts_with("/api/"))
        return ServeApiRequest();

    /* Reading in /storage/ is allowed only for authorized user
     * and only inside own directory */
    if (GetPath().starts_with("/storage/")) {
        if (!IsAuthorizedRequest())
            return make_auth_redirect_response(*this);

        if (!is_path_in_user_storage(path, auth_login))
            return make_http_response(*this, HTTP_STATUS_FORBIDDEN,
                "<p>Reading in /storage/ is allowed only inside"
                " own directory.</p>\n");

        if (TargetIsDirectory(target))
            return ServeDirRequest();
    }

    return ServeFileRequest();
}
