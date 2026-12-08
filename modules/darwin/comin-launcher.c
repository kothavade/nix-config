#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

int main(void)
{
    if (geteuid() != 0) {
        fputs("Comin Deploy runs as a system LaunchDaemon.\n", stderr);
        return 1;
    }

    // Stay alive as the launchd process so the changing comin executable is
    // a child of the same macOS App Management identity.
    char *const args[] = {
        "/etc/comin/env/bin/comin", "run", "--config", "/etc/comin/config.yaml", NULL
    };
    pid_t pid;
    int error = posix_spawn(&pid, args[0], NULL, NULL, args, environ);
    if (error != 0) {
        errno = error;
        perror(args[0]);
        return 1;
    }

    int status;
    while (waitpid(pid, &status, 0) == -1) {
        if (errno != EINTR) {
            perror("waitpid");
            return 1;
        }
    }
    // launchd manages the whole process group when stopping the job.
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
