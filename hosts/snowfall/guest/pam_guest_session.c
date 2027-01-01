// Authentication can resume a shared desktop. Only one PAM session may
// create and manage its private mounts at a time.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <security/pam_modules.h>
#include <stdint.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define VISIT "snowfall-guest-visit"
#define GUARD "snowfall-guest-lock"

static int guest(pam_handle_t *pamh)
{
    const char *user;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || !user)
        return PAM_USER_UNKNOWN;
    return strcmp(user, "guest") == 0 ? PAM_SUCCESS : PAM_IGNORE;
}

static void release_lock(pam_handle_t *pamh, void *data, int status)
{
    close((int)(intptr_t)data);
}

static int hold(pam_handle_t *pamh, const char *key, const char *path, int operation)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0)
        return -1;
    if (flock(fd, operation | LOCK_NB) != 0 ||
        pam_set_data(pamh, key, (void *)(intptr_t)fd, release_lock) != PAM_SUCCESS) {
        close(fd);
        return -1;
    }
    return 0;
}

static int visit_unit(const char *action)
{
    pid_t child = fork();
    if (child < 0)
        return -1;
    if (child == 0) {
        char *const env[] = { NULL };
        execle(SYSTEMCTL, "systemctl", "--no-ask-password", action, VISIT ".service", NULL, env);
        _exit(127);
    }
    int status;
    while (waitpid(child, &status, 0) < 0)
        if (errno != EINTR)
            return -1;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : -1;
}

static int join_visit(void)
{
    int fd = open("/run/" VISIT "/namespace", O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    // The helper may share its filesystem context with other Qt threads.
    int ok = unshare(CLONE_FS) == 0 && setns(fd, CLONE_NEWNS) == 0 &&
             access("/run/" VISIT "/storage/ready", F_OK) == 0;
    close(fd);
    return ok ? 0 : -1;
}

PAM_EXTERN int pam_sm_open_session(pam_handle_t *pamh, int flags, int argc, const char **argv)
{
    int result = guest(pamh);
    if (result != PAM_SUCCESS)
        return result;

    // Stop and seed withdraw readiness before attempting the exclusive
    // lock. An admitted transaction keeps the shared lock until pam_end.
    struct stat marker;
    if (argc != 4 || hold(pamh, GUARD, argv[0], LOCK_SH) != 0 ||
        lstat(argv[1], &marker) != 0 || !S_ISREG(marker.st_mode) || marker.st_uid != 0)
        return PAM_SESSION_ERR;

    if (strcmp(argv[2], "greeter") == 0) {
        if (hold(pamh, VISIT, argv[3], LOCK_EX) != 0 ||
            visit_unit("restart") != 0)
            return PAM_SESSION_ERR;
    } else if (strcmp(argv[2], "manager") != 0) {
        return PAM_SESSION_ERR;
    }
    return join_visit() == 0 ? PAM_SUCCESS : PAM_SESSION_ERR;
}

PAM_EXTERN int pam_sm_close_session(pam_handle_t *pamh, int flags, int argc, const char **argv)
{
    const void *reservation;
    if (pam_get_data(pamh, VISIT, &reservation) == PAM_SUCCESS &&
        visit_unit("stop") != 0)
        return PAM_SESSION_ERR;
    return PAM_SUCCESS;
}
