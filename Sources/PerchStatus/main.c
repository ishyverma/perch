// perch-status <folder>
//
// Claude Code runs this as its status line. It saves the status data to
// <folder>/status.json for Perch, then runs the user's own status line command
// from <folder>/command with the same input. Whatever fails, the user's
// status line still runs.
//
// perch-status --ask <socket>
//
// Claude Code runs this when it needs permission for something. It hands the
// request to Perch and waits for the answer. If Perch is not there, or does not
// decide, it prints nothing and Claude asks in the terminal as usual.

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static char *read_all(int fd, size_t *length) {
    size_t capacity = 64 * 1024, used = 0;
    char *data = malloc(capacity + 1);
    if (!data) return NULL;
    for (;;) {
        ssize_t n = read(fd, data + used, capacity - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        used += (size_t)n;
        if (used == capacity) {
            char *bigger = realloc(data, capacity * 2 + 1);
            if (!bigger) break;
            data = bigger;
            capacity *= 2;
        }
    }
    data[used] = 0;
    *length = used;
    return data;
}

static int write_all(int fd, const char *data, size_t length) {
    while (length > 0) {
        ssize_t n = write(fd, data, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        data += n;
        length -= (size_t)n;
    }
    return 1;
}

static int ask(const char *path) {
    size_t length = 0;
    char *request = read_all(STDIN_FILENO, &length);
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    if (!request || strlen(path) >= sizeof address.sun_path) return 0;
    strcpy(address.sun_path, path);
    signal(SIGPIPE, SIG_IGN);
    int perch = socket(AF_UNIX, SOCK_STREAM, 0);
    if (perch < 0 || connect(perch, (struct sockaddr *)&address, sizeof address) != 0) return 0;
    // The zero byte after the request marks its end.
    if (!write_all(perch, request, length + 1)) return 0;
    size_t answer_length = 0;
    char *answer = read_all(perch, &answer_length);
    if (answer) write_all(STDOUT_FILENO, answer, answer_length);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 3 && strcmp(argv[1], "--ask") == 0) return ask(argv[2]);
    size_t length = 0;
    char *input = read_all(STDIN_FILENO, &length);
    if (!input || argc < 2) return 0;

    char target[1024], temporary[1024], saved[1024];
    snprintf(target, sizeof target, "%s/status.json", argv[1]);
    snprintf(temporary, sizeof temporary, "%s/status.%d.tmp", argv[1], getpid());
    snprintf(saved, sizeof saved, "%s/command", argv[1]);

    int fd = open(temporary, O_RDWR | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) {
        // The swap is atomic, so Perch never reads half a file.
        if (!write_all(fd, input, length) || rename(temporary, target) != 0) unlink(temporary);
    } else {
        FILE *scratch = tmpfile();
        if (scratch) { fd = fileno(scratch); write_all(fd, input, length); }
    }

    int command_file = open(saved, O_RDONLY);
    if (command_file < 0) return 0;
    size_t command_length = 0;
    char *command = read_all(command_file, &command_length);
    close(command_file);
    if (!command || command_length == 0) return 0;

    if (fd >= 0) {
        lseek(fd, 0, SEEK_SET);
        dup2(fd, STDIN_FILENO);
        if (fd > STDERR_FILENO) close(fd);
    }
    execl("/bin/sh", "sh", "-c", command, (char *)NULL);
    return 0;
}
