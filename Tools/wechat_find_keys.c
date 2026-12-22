/*
 * wechat_find_keys.c - 从运行中的 Mac 微信进程内存提取 SQLCipher 密钥
 *
 * 参考自 https://github.com/9Ashwin/wechat-mac-extract 的
 * find_all_keys_macos.c，并按本项目需要做了收紧：
 *   - 只处理一个账号的 db_storage，避免多账号相对路径冲突；
 *   - 不向终端打印密钥明文，密钥只写入 0600 权限的 JSON 文件；
 *   - 自动发现微信数据目录；发现多个账号时要求显式指定 --db-dir。
 *
 * 原理：微信 4.x 在进程内存中缓存 x'<64hex_enc_key><32hex_salt>'。
 * 每个数据库文件头 16 字节即 salt，按 salt 匹配即可得到该库的 enc_key。
 *
 * 前置条件（与参考项目一致）：
 *   - 以 root 运行（sudo），微信需允许 task_for_pid；
 *   - 官方微信带 Hardened Runtime，需要 ad-hoc 重签名副本（WCRefine 安装器
 *     生成的副本本身就是 ad-hoc 签名），或自行对已授权副本重签名。
 *
 * 构建：make all（产物 build/wechat-find-keys）
 * 用法：sudo build/wechat-find-keys [--pid PID] [--db-dir DB_STORAGE]
 *                                  [--output all_keys.json]
 */

#include <dirent.h>
#include <errno.h>
#include <ftw.h>
#include <glob.h>
#include <limits.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pwd.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define MAX_KEYS 512
#define MAX_DBS 1024
#define KEY_SIZE 32
#define SALT_SIZE 16
#define HEX_KEY_LEN 64
#define HEX_SALT_LEN 32
#define HEX_PATTERN_LEN (HEX_KEY_LEN + HEX_SALT_LEN) /* 96 */
#define CHUNK_SIZE (2 * 1024 * 1024)
#define PATH_BUF_SIZE 1024

typedef struct {
    char key_hex[HEX_KEY_LEN + 1];
    char salt_hex[HEX_SALT_LEN + 1];
} key_entry_t;

static char g_db_names[MAX_DBS][PATH_BUF_SIZE];
static char g_db_salts[MAX_DBS][HEX_SALT_LEN + 1];
static int g_db_count = 0;

static char g_current_base[PATH_BUF_SIZE];
static size_t g_current_base_len = 0;

static int is_hex_char(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
           (c >= 'A' && c <= 'F');
}

static void to_lower_hex(char *text) {
    for (size_t i = 0; text[i]; i++) {
        if (text[i] >= 'A' && text[i] <= 'F') text[i] = (char)(text[i] + 32);
    }
}

/* 读取数据库文件前 16 字节作为 salt；未加密的 SQLite 文件返回 -1。 */
static int read_db_salt(const char *path, char *salt_hex_out) {
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    unsigned char header[SALT_SIZE];
    size_t got = fread(header, 1, SALT_SIZE, f);
    fclose(f);
    if (got != SALT_SIZE) return -1;
    if (memcmp(header, "SQLite format 3", 15) == 0) return -1;
    for (int i = 0; i < SALT_SIZE; i++) {
        snprintf(salt_hex_out + i * 2, 3, "%02x", header[i]);
    }
    salt_hex_out[HEX_SALT_LEN] = '\0';
    return 0;
}

static int nftw_collect_db(const char *fpath, const struct stat *sb, int typeflag,
                           struct FTW *ftwbuf) {
    (void)sb;
    (void)ftwbuf;
    if (typeflag != FTW_F) return 0;
    size_t len = strlen(fpath);
    if (len < 4 || strcmp(fpath + len - 3, ".db") != 0) return 0;
    if (len > 7 && strcmp(fpath + len - 7, "-wal.db") == 0) return 0;
    if (g_db_count >= MAX_DBS) return 0;

    char salt[HEX_SALT_LEN + 1];
    if (read_db_salt(fpath, salt) != 0) return 0;

    const char *rel = NULL;
    if (g_current_base_len > 0 &&
        strncmp(fpath, g_current_base, g_current_base_len) == 0 &&
        fpath[g_current_base_len] == '/') {
        rel = fpath + g_current_base_len + 1;
    } else {
        rel = strrchr(fpath, '/');
        rel = rel ? rel + 1 : fpath;
    }
    if (strlen(rel) >= PATH_BUF_SIZE) return 0;

    strncpy(g_db_names[g_db_count], rel, PATH_BUF_SIZE - 1);
    g_db_names[g_db_count][PATH_BUF_SIZE - 1] = '\0';
    strcpy(g_db_salts[g_db_count], salt);
    printf("  发现加密数据库: %s\n", g_db_names[g_db_count]);
    g_db_count++;
    return 0;
}

static int collect_dbs_in_dir(const char *db_storage) {
    char resolved[PATH_MAX];
    const char *base = db_storage;
    if (realpath(db_storage, resolved) != NULL) base = resolved;
    snprintf(g_current_base, sizeof(g_current_base), "%s", base);
    g_current_base_len = strlen(g_current_base);
    while (g_current_base_len > 1 &&
           g_current_base[g_current_base_len - 1] == '/') {
        g_current_base[--g_current_base_len] = '\0';
    }
    return nftw(base, nftw_collect_db, 20, FTW_PHYS);
}

static int discover_db_dirs(char dirs[][PATH_BUF_SIZE], int max_dirs) {
    const char *home = getenv("HOME");
    const char *sudo_user = getenv("SUDO_USER");
    if (sudo_user && sudo_user[0]) {
        struct passwd *pw = getpwnam(sudo_user);
        if (pw && pw->pw_dir) home = pw->pw_dir;
    }
    if (!home || !home[0]) return 0;

    int count = 0;
    const char *patterns[2] = {
        "%s/Library/Containers/com.tencent.xinWeChat/Data/Documents/"
        "xwechat_files/*/db_storage",
        "%s/Documents/xwechat_files/*/db_storage",
    };
    for (size_t p = 0; p < sizeof(patterns) / sizeof(patterns[0]); p++) {
        char pattern[PATH_BUF_SIZE];
        int written = snprintf(pattern, sizeof(pattern), patterns[p], home);
        if (written <= 0 || (size_t)written >= sizeof(pattern)) continue;
        glob_t matches;
        memset(&matches, 0, sizeof(matches));
        if (glob(pattern, 0, NULL, &matches) != 0) {
            globfree(&matches);
            continue;
        }
        for (size_t i = 0; i < matches.gl_pathc && count < max_dirs; i++) {
            const char *candidate = matches.gl_pathv[i];
            struct stat st;
            if (stat(candidate, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
            int duplicate = 0;
            for (int j = 0; j < count; j++) {
                if (strcmp(dirs[j], candidate) == 0) {
                    duplicate = 1;
                    break;
                }
            }
            if (duplicate) continue;
            if (strlen(candidate) >= PATH_BUF_SIZE) continue;
            strcpy(dirs[count], candidate);
            count++;
        }
        globfree(&matches);
    }
    return count;
}

static pid_t find_wechat_pid(void) {
    FILE *fp = popen("pgrep -x WeChat 2>/dev/null", "r");
    if (!fp) return -1;
    char line[64];
    pid_t first = -1;
    int total = 0;
    while (fgets(line, sizeof(line), fp)) {
        char *end = NULL;
        long value = strtol(line, &end, 10);
        if (end == line || value <= 0) continue;
        if (first < 0) first = (pid_t)value;
        total++;
    }
    pclose(fp);
    if (first > 0 && total > 1) {
        fprintf(stderr,
                "[!] 发现 %d 个微信进程，使用第一个 PID=%d；"
                "多开时请用 --pid 指定目标\n",
                total, (int)first);
    }
    return first;
}

static void print_usage(const char *argv0) {
    fprintf(stderr,
            "用法: sudo %s [--pid PID] [--db-dir DB_STORAGE] [--output FILE]\n"
            "  --pid PID           指定微信进程 PID（默认自动查找 WeChat）\n"
            "  --db-dir DB_STORAGE 指定一个账号的 db_storage 目录；省略时自动检测，\n"
            "                      检测到多个账号时必须显式指定\n"
            "  --output FILE       密钥输出文件（默认 all_keys.json，0600 权限）\n",
            argv0);
}

static void fprint_json_string(FILE *out, const char *text) {
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p == '"' || *p == '\\') {
            fputc('\\', out);
            fputc(*p, out);
        } else if (*p < 0x20) {
            fprintf(out, "\\u%04x", *p);
        } else {
            fputc(*p, out);
        }
    }
    fputc('"', out);
}

int main(int argc, char *argv[]) {
    char db_dir[PATH_BUF_SIZE] = {0};
    char output_path[PATH_BUF_SIZE] = "all_keys.json";
    pid_t pid = -1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if (strcmp(argv[i], "--pid") == 0 && i + 1 < argc) {
            pid = (pid_t)atoi(argv[++i]);
        } else if (strncmp(argv[i], "--pid=", 6) == 0) {
            pid = (pid_t)atoi(argv[i] + 6);
        } else if (strcmp(argv[i], "--db-dir") == 0 && i + 1 < argc) {
            if (db_dir[0]) {
                fprintf(stderr, "错误：只支持指定一个账号的 --db-dir\n");
                return 2;
            }
            snprintf(db_dir, sizeof(db_dir), "%s", argv[++i]);
        } else if (strncmp(argv[i], "--db-dir=", 9) == 0) {
            if (db_dir[0]) {
                fprintf(stderr, "错误：只支持指定一个账号的 --db-dir\n");
                return 2;
            }
            snprintf(db_dir, sizeof(db_dir), "%s", argv[i] + 9);
        } else if (strcmp(argv[i], "--output") == 0 && i + 1 < argc) {
            snprintf(output_path, sizeof(output_path), "%s", argv[++i]);
        } else if (strncmp(argv[i], "--output=", 9) == 0) {
            snprintf(output_path, sizeof(output_path), "%s", argv[i] + 9);
        } else if (argv[i][0] != '-' && pid <= 0) {
            pid = (pid_t)atoi(argv[i]);
        } else {
            fprintf(stderr, "错误：未知参数 %s\n", argv[i]);
            print_usage(argv[0]);
            return 2;
        }
    }

    if (pid <= 0) pid = find_wechat_pid();
    if (pid <= 0) {
        fprintf(stderr, "错误：未找到运行中的微信进程（WeChat）\n");
        return 1;
    }

    if (!db_dir[0]) {
        char candidates[16][PATH_BUF_SIZE];
        int count = discover_db_dirs(candidates, 16);
        if (count == 0) {
            fprintf(stderr,
                    "错误：未找到微信数据库目录。请用 --db-dir 指定账号的 "
                    "db_storage 目录\n");
            return 1;
        }
        if (count > 1) {
            fprintf(stderr,
                    "错误：检测到 %d 个微信账号，请用 --db-dir 指定要提取密钥的账号：\n",
                    count);
            for (int i = 0; i < count; i++) {
                fprintf(stderr, "  %s\n", candidates[i]);
            }
            return 2;
        }
        snprintf(db_dir, sizeof(db_dir), "%s", candidates[0]);
    }

    struct stat st;
    if (stat(db_dir, &st) != 0 || !S_ISDIR(st.st_mode)) {
        fprintf(stderr, "错误：数据库目录不存在或不是目录：%s\n", db_dir);
        return 2;
    }

    printf("============================================================\n");
    printf("  Mac 微信内存密钥扫描器（只读、本地）\n");
    printf("============================================================\n");
    printf("微信 PID: %d\n", (int)pid);
    printf("数据目录: %s\n", db_dir);

    if (geteuid() != 0) {
        fprintf(stderr,
                "[!] 当前不是 root；task_for_pid 通常需要 sudo。\n");
    }

    mach_port_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    if (kr != KERN_SUCCESS) {
        fprintf(stderr,
                "task_for_pid 失败：%d\n"
                "请确认：(1) 使用 sudo 运行；(2) 目标微信副本已 ad-hoc 重签名"
                "（WCRefine 副本本身即 ad-hoc 签名）。\n",
                kr);
        return 1;
    }

    printf("\n扫描数据库文件...\n");
    if (collect_dbs_in_dir(db_dir) != 0) {
        fprintf(stderr, "错误：遍历数据库目录失败：%s\n", strerror(errno));
        return 1;
    }
    printf("找到 %d 个加密数据库\n", g_db_count);
    if (g_db_count == 0) {
        fprintf(stderr, "错误：没有发现可匹配的加密数据库\n");
        return 1;
    }

    printf("\n扫描进程内存中的 x'<key><salt>' 密钥...\n");
    key_entry_t keys[MAX_KEYS];
    int key_count = 0;
    size_t total_scanned = 0;
    int region_count = 0;

    mach_vm_address_t addr = 0;
    while (1) {
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t info_count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj_name = MACH_PORT_NULL;

        kr = mach_vm_region(task, &addr, &size, VM_REGION_BASIC_INFO_64,
                            (vm_region_info_t)&info, &info_count, &obj_name);
        if (kr != KERN_SUCCESS) break;
        if (size == 0) {
            addr++;
            continue;
        }

        if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) ==
            (VM_PROT_READ | VM_PROT_WRITE)) {
            region_count++;
            mach_vm_address_t ca = addr;
            while (ca < addr + size) {
                mach_vm_size_t cs = addr + size - ca;
                if (cs > CHUNK_SIZE) cs = CHUNK_SIZE;
                vm_offset_t data = 0;
                mach_msg_type_number_t dc = 0;
                kr = mach_vm_read(task, ca, cs, &data, &dc);
                if (kr == KERN_SUCCESS) {
                    const unsigned char *buf = (const unsigned char *)data;
                    total_scanned += dc;
                    for (size_t i = 0;
                         i + HEX_PATTERN_LEN + 3 <= dc; i++) {
                        if (buf[i] != 'x' || buf[i + 1] != '\'') continue;
                        int valid = 1;
                        for (int j = 0; j < HEX_PATTERN_LEN; j++) {
                            if (!is_hex_char(buf[i + 2 + j])) {
                                valid = 0;
                                break;
                            }
                        }
                        if (!valid) continue;
                        if (buf[i + 2 + HEX_PATTERN_LEN] != '\'') continue;

                        char key_hex[HEX_KEY_LEN + 1];
                        char salt_hex[HEX_SALT_LEN + 1];
                        memcpy(key_hex, buf + i + 2, HEX_KEY_LEN);
                        key_hex[HEX_KEY_LEN] = '\0';
                        memcpy(salt_hex, buf + i + 2 + HEX_KEY_LEN,
                               HEX_SALT_LEN);
                        salt_hex[HEX_SALT_LEN] = '\0';
                        to_lower_hex(key_hex);
                        to_lower_hex(salt_hex);

                        int dup = 0;
                        for (int k = 0; k < key_count; k++) {
                            if (strcmp(keys[k].key_hex, key_hex) == 0 &&
                                strcmp(keys[k].salt_hex, salt_hex) == 0) {
                                dup = 1;
                                break;
                            }
                        }
                        if (dup) continue;
                        if (key_count < MAX_KEYS) {
                            strcpy(keys[key_count].key_hex, key_hex);
                            strcpy(keys[key_count].salt_hex, salt_hex);
                            key_count++;
                        }
                    }
                    mach_vm_deallocate(mach_task_self(), data, dc);
                }
                if (cs > HEX_PATTERN_LEN + 3) {
                    ca += cs - (HEX_PATTERN_LEN + 3);
                } else {
                    ca += cs;
                }
            }
        }
        addr += size;
    }

    printf("扫描完成：%zuMB，%d 个可读写区域，%d 个候选密钥\n",
           total_scanned / 1024 / 1024, region_count, key_count);

    int matched = 0;
    int matched_db[MAX_DBS];
    for (int d = 0; d < g_db_count; d++) matched_db[d] = -1;
    for (int i = 0; i < key_count; i++) {
        for (int d = 0; d < g_db_count; d++) {
            if (strcmp(keys[i].salt_hex, g_db_salts[d]) == 0) {
                if (matched_db[d] < 0) {
                    matched_db[d] = i;
                    matched++;
                }
                break;
            }
        }
    }
    printf("\n匹配结果：%d/%d 个数据库找到密钥\n", matched, g_db_count);
    for (int d = 0; d < g_db_count; d++) {
        if (matched_db[d] >= 0) {
            printf("  已匹配: %s\n", g_db_names[d]);
        }
    }

    umask(077);
    char tmp_path[PATH_BUF_SIZE + 16];
    int wt = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d", output_path,
                      (int)getpid());
    if (wt <= 0 || (size_t)wt >= sizeof(tmp_path)) {
        fprintf(stderr, "错误：输出路径过长\n");
        return 1;
    }
    FILE *fp = fopen(tmp_path, "w");
    if (!fp) {
        fprintf(stderr, "错误：无法写入 %s：%s\n", tmp_path, strerror(errno));
        return 1;
    }
    fprintf(fp, "{\n");
    int first = 1;
    for (int d = 0; d < g_db_count; d++) {
        int ki = matched_db[d];
        if (ki < 0) continue;
        if (!first) fprintf(fp, ",\n");
        fprintf(fp, "  ");
        fprint_json_string(fp, g_db_names[d]);
        fprintf(fp, ": {\"enc_key\": \"%s\"}", keys[ki].key_hex);
        first = 0;
    }
    fprintf(fp, "\n}\n");
    if (fclose(fp) != 0) {
        fprintf(stderr, "错误：写入密钥文件失败\n");
        unlink(tmp_path);
        return 1;
    }
    chmod(tmp_path, 0600);
    if (rename(tmp_path, output_path) != 0) {
        fprintf(stderr, "错误：无法保存 %s：%s\n", output_path,
                strerror(errno));
        unlink(tmp_path);
        return 1;
    }
    printf("\n已写入 %s（权限 0600，请勿分享）\n", output_path);
    return matched > 0 ? 0 : 1;
}
