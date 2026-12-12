#include <string>
#include <vector>

bool dir_access_ok(const std::string &dpath);
bool file_access_ok(const std::string &fpath);
size_t file_size(const std::string &fpath);
std::string download_file(const std::string &fpath);
int upload_file(const std::string &fpath, const std::string &content);
int remove_file(const std::string &fpath);
int create_dir(const std::string &dpath);
bool is_path_in_user_storage(const std::string &path, const std::string &login);
std::vector<std::string> list_dir(const std::string &dpath);