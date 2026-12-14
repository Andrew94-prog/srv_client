/* Interaction between server and mysql database: connection
 * management, storage of users with salted password hashes and
 * of cookies for authorization of users */

#include <cerrno>
#include <cctype>
#include <memory>
#include <string>
#include <unistd.h>

#include <cppconn/connection.h>
#include <cppconn/driver.h>
#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>
#include <cppconn/statement.h>
#include <random>

#include "libdb/srv_db.h"
#include "srv_config.h"
#include "srv_defs.h"

/* Name of table with users and of table with cookies */
#define USERS_TABLE     "users"
#define COOKIES_TABLE   "user_cookies"

std::unique_ptr<sql::Connection> db_conn;

/* Generate string of n_bytes random bytes as hex string */
std::string random_hex_string(size_t n_bytes)
{
    static std::random_device rd;
    static const char digits[] = "0123456789abcdef";
    std::string out;

    for (size_t i = 0; i < n_bytes; i++) {
        unsigned char byte = static_cast<unsigned char>(rd());

        out += digits[byte >> 4];
        out += digits[byte & 0xf];
    }
    return out;
}

/* Check that login can be safely used as key in database and
 * as name of directory in /storage: latin letters, digits,
 * '_' and '-', from 1 to 64 characters */
static bool login_valid(const std::string &login)
{
    if (login.empty() || login.size() > 64)
        return false;

    for (unsigned char c : login)
        if (!isalnum(c) && c != '_' && c != '-')
            return false;

    return true;
}

/* Compute salted sha-256 hash of password. Hashing is done by
 * mysql (SHA2 function), so no crypto library is needed */
static std::string password_hash(const std::string &salt,
                                 const std::string &password)
{
    std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
            prepareStatement("SELECT SHA2(CONCAT(?, ?), 256)"));
    stmt->setString(1, salt);
    stmt->setString(2, password);

    std::unique_ptr<sql::ResultSet> res(stmt->executeQuery());
    if (!res->next())
        return "";

    return res->getString(1);
}

extern "C" int open_srv_db(void)
{
    try {
        sql::Driver *driver = get_driver_instance();

        db_conn.reset(driver->connect(SRV_CONFIG.db_socket,
                SRV_CONFIG.db_user, SRV_CONFIG.db_password));

        std::unique_ptr<sql::Statement> stmt(db_conn->createStatement());

        /* Check that database db_name exists and is accessible */
        stmt->execute("USE " + std::string(SRV_CONFIG.db_name));

        /* Check read access */
        std::unique_ptr<sql::ResultSet>
                res(stmt->executeQuery("SHOW TABLES"));

        /* Check access for modification without touching existing
         * data: create, modify and drop temporary table */
        stmt->execute("CREATE TEMPORARY TABLE srv_db_check (id INT)");
        stmt->execute("INSERT INTO srv_db_check VALUES (1)");
        stmt->execute("DROP TEMPORARY TABLE srv_db_check");

        /* Tables for users and their cookies. Login is primary
         * key of user record for fast access, cookie is primary
         * key of cookie record for fast search of login, index
         * on login allows to find all cookies of one user.
         * Valid is false until all operations of user creation
         * on server succeeded, invalid users can not login */
        stmt->execute("CREATE TABLE IF NOT EXISTS " USERS_TABLE " ("
                "login VARCHAR(64) NOT NULL PRIMARY KEY,"
                "salt CHAR(32) NOT NULL,"
                "password_hash CHAR(64) NOT NULL,"
                "valid BOOLEAN NOT NULL DEFAULT FALSE,"
                "created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP"
                ") ENGINE=InnoDB");
        stmt->execute("CREATE TABLE IF NOT EXISTS " COOKIES_TABLE " ("
                "cookie CHAR(32) NOT NULL PRIMARY KEY,"
                "login VARCHAR(64) NOT NULL,"
                "created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,"
                "KEY (login)"
                ") ENGINE=InnoDB");

        /* Migration for databases created before the 'valid'
         * field: adding of an already existing column is
         * not an error */
        try {
            stmt->execute("ALTER TABLE " USERS_TABLE
                    " ADD COLUMN valid BOOLEAN NOT NULL DEFAULT FALSE");
        } catch (const sql::SQLException &e) {
            if (e.getErrorCode() != 1060) /* ER_DUP_FIELDNAME */
                throw;
        }
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "connection with database failed: %s "
                "(error %d, state %s)\n", e.what(), e.getErrorCode(),
                e.getSQLState().c_str());
        db_conn.reset();
        return -ECONNREFUSED;
    }

    LOG(LOG_INFO1, "connected to database %s\n", SRV_CONFIG.db_name);
    return 0;
}

int srv_db_create_user(const std::string &login,
                       const std::string &password)
{
    if (!login_valid(login))
        return -EINVAL;
    if (password.empty() || password.size() > 256)
        return -EINVAL;

    try {
        std::string salt = random_hex_string(16);
        std::string hash = password_hash(salt, password);
        if (hash.empty())
            return -EIO;

        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("INSERT INTO " USERS_TABLE
                " (login, salt, password_hash, valid)"
                " VALUES (?, ?, ?, FALSE)"));
        stmt->setString(1, login);
        stmt->setString(2, salt);
        stmt->setString(3, hash);

        try {
            stmt->executeUpdate();
        } catch (const sql::SQLException &e) {
            /* Duplicate value of primary key means that
             * login is already taken */
            if (e.getErrorCode() == 1062)
                return -EEXIST;
            throw;
        }
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "creation of user %s failed: %s (error %d)\n",
                login.c_str(), e.what(), e.getErrorCode());
        return -EIO;
    }

    return 0;
}

int srv_db_validate_user(const std::string &login)
{
    if (!login_valid(login))
        return -EINVAL;

    try {
        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("UPDATE " USERS_TABLE
                " SET valid = TRUE WHERE login = ?"));
        stmt->setString(1, login);

        if (!stmt->executeUpdate())
            return -ENOENT;

        return 0;
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "validation of user %s failed: %s (error %d)\n",
                login.c_str(), e.what(), e.getErrorCode());
        return -EIO;
    }
}

int srv_db_check_user_password(const std::string &login,
                               const std::string &password)
{
    if (!login_valid(login) || password.empty())
        return -EACCES;

    try {
        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("SELECT salt, password_hash, valid"
                " FROM " USERS_TABLE " WHERE login = ?"));
        stmt->setString(1, login);

        std::unique_ptr<sql::ResultSet> res(stmt->executeQuery());
        if (!res->next())
            return -ENOENT;

        std::string salt = res->getString(1);
        std::string hash = res->getString(2);
        bool valid = res->getBoolean(3);

        if (password_hash(salt, password) != hash || !valid)
            return -EACCES;

        return 0;
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "check of user %s failed: %s (error %d)\n",
                login.c_str(), e.what(), e.getErrorCode());
        return -EIO;
    }
}

std::string srv_db_create_cookie(const std::string &login)
{
    if (!login_valid(login))
        return "";

    try {
        std::string cookie = random_hex_string(16);

        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("INSERT INTO " COOKIES_TABLE
                " (cookie, login) VALUES (?, ?)"));
        stmt->setString(1, cookie);
        stmt->setString(2, login);
        stmt->executeUpdate();

        return cookie;
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "creation of cookie for user %s failed: %s"
                " (error %d)\n", login.c_str(), e.what(),
                e.getErrorCode());
        return "";
    }
}

std::string srv_db_login_by_cookie(const std::string &cookie)
{
    if (cookie.empty() || cookie.size() > 32)
        return "";

    try {
        /* Login is returned only for valid user: invalid user
         * can not authorize by cookie */
        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("SELECT " COOKIES_TABLE ".login"
                " FROM " COOKIES_TABLE " INNER JOIN " USERS_TABLE
                " ON " COOKIES_TABLE ".login = " USERS_TABLE ".login"
                " WHERE " COOKIES_TABLE ".cookie = ? AND "
                USERS_TABLE ".valid = TRUE"));
        stmt->setString(1, cookie);

        std::unique_ptr<sql::ResultSet> res(stmt->executeQuery());
        if (!res->next())
            return "";

        return res->getString(1);
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "search of login by cookie failed: %s"
                " (error %d)\n", e.what(), e.getErrorCode());
        return "";
    }
}

int srv_db_remove_cookie(const std::string &cookie)
{
    if (cookie.empty())
        return -EINVAL;

    try {
        std::unique_ptr<sql::PreparedStatement> stmt(db_conn->
                prepareStatement("DELETE FROM " COOKIES_TABLE
                " WHERE cookie = ?"));
        stmt->setString(1, cookie);
        stmt->executeUpdate();

        return 0;
    } catch (const sql::SQLException &e) {
        LOG(LOG_ERROR, "removal of cookie failed: %s (error %d)\n",
                e.what(), e.getErrorCode());
        return -EIO;
    }
}
