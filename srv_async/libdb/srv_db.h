#ifndef SRV_DB_H
#define SRV_DB_H

/* Interface between server and mysql database.
 * open_srv_db() is callable from both C and C++ sources,
 * other functions and db_conn only from C++ sources */

#ifdef __cplusplus
extern "C" {
#endif

/* Establish connection with mysql database using 'db_socket',
 * 'db_user', 'db_password' from SRV_CONFIG, check that database
 * 'db_name' is accessible for read and modification and create
 * tables for users and their cookies if they do not exist yet.
 * On success connection is stored in db_conn.
 * Returns 0 on success, negative error code on failure */
int open_srv_db(void);

#ifdef __cplusplus
}

#include <memory>
#include <string>

namespace sql {
class Connection;
}

/* Connection with mysql database, valid after successful
 * call of open_srv_db() */
extern std::unique_ptr<sql::Connection> db_conn;

/* Create new user: store record with login as key, random salt
 * and salted sha-256 hash of password. Cookie is generated and
 * stored too, so new user is immediately authorized.
 * Returns 0 on success, -EEXIST if login is already taken,
 * -EINVAL if login or password is invalid, negative error code
 * on database failure */
int srv_db_create_user(const std::string &login,
                       const std::string &password);

/* Check password of existing user by login: get salt and
 * password hash from database, compute hash of entered password
 * with the same salt and compare them.
 * Returns 0 on success, -ENOENT if login is not found,
 * -EACCES if password does not match, negative error code
 * on database failure */
int srv_db_check_user_password(const std::string &login,
                               const std::string &password);

/* Generate new cookie and store record linking it with login.
 * Returns cookie as string or "" on failure */
std::string srv_db_create_cookie(const std::string &login);

/* Set 'valid' field of user to true: user can login and
 * authorize only after all operations of user creation on
 * server succeeded. Returns 0 on success, -EINVAL if login
 * is invalid, -ENOENT if there is no such user, -EIO on
 * database failure */
int srv_db_validate_user(const std::string &login);

/* Get login of user matching the cookie.
 * Returns login or "" if there is no such cookie */
std::string srv_db_login_by_cookie(const std::string &cookie);

/* Remove record of cookie, the session becomes invalid.
 * Removing of unknown cookie is not an error. Returns 0 on
 * success, -EINVAL if cookie is empty, -EIO on database
 * failure */
int srv_db_remove_cookie(const std::string &cookie);

#endif /* __cplusplus */

#endif /* SRV_DB_H */
