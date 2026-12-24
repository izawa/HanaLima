// A socket passed with SCM_RIGHTS can arrive with its receive side shut down if the sender
// closed its own copy before the receiver called recvmsg, and an unrelated Unix socket was
// freed in between, by any process.
//
//   cc -Wall -o repro repro.c && ./repro
//
// No privileges, entitlements or other files are needed. Takes about 12 seconds.
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <poll.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#define ROUNDS 200

enum passed { UNIX_DGRAM, TCP_STREAM, PIPE };
enum trigger { NOTHING, SAME_PROCESS, OTHER_PROCESS };

static void check(int ok, const char *what) {
    if (!ok) { perror(what); exit(2); }
}

union control { struct cmsghdr header; char bytes[CMSG_SPACE(sizeof(int))]; };

static void close_checked(int fd) { check(close(fd) == 0, "close"); }

static void send_descriptor(int stream, int fd) {
    char byte = 0;
    struct iovec iov = { &byte, 1 };
    union control control = { 0 };
    struct msghdr message = { .msg_iov = &iov, .msg_iovlen = 1,
                              .msg_control = &control, .msg_controllen = sizeof control };
    struct cmsghdr *header = CMSG_FIRSTHDR(&message);
    header->cmsg_len = CMSG_LEN(sizeof fd);
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    memcpy(CMSG_DATA(header), &fd, sizeof fd);
    check(sendmsg(stream, &message, 0) == 1, "sendmsg");
}

static int receive_descriptor(int stream) {
    char byte;
    struct iovec iov = { &byte, 1 };
    union control control;
    struct msghdr message = { .msg_iov = &iov, .msg_iovlen = 1,
                              .msg_control = &control, .msg_controllen = sizeof control };
    check(recvmsg(stream, &message, 0) == 1, "recvmsg");
    struct cmsghdr *header = CMSG_FIRSTHDR(&message);
    check(header && !(message.msg_flags & MSG_CTRUNC) && header->cmsg_level == SOL_SOCKET
          && header->cmsg_type == SCM_RIGHTS && header->cmsg_len == CMSG_LEN(sizeof(int))
          && message.msg_controllen >= header->cmsg_len, "control message");
    int fd;
    memcpy(&fd, CMSG_DATA(header), sizeof fd);
    return fd;
}

// ends[0] stays with the sender and is written to; ends[1] is passed and read from.
static void make_ends(enum passed kind, int ends[2]) {
    if (kind == UNIX_DGRAM) {
        check(socketpair(AF_UNIX, SOCK_DGRAM, 0, ends) == 0, "socketpair");
    } else if (kind == PIPE) {
        int p[2];
        check(pipe(p) == 0, "pipe");
        ends[0] = p[1]; ends[1] = p[0];
    } else {
        struct sockaddr_in address = { .sin_len = sizeof address, .sin_family = AF_INET,
                                       .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
        socklen_t length = sizeof address;
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        check(bind(listener, (struct sockaddr *)&address, length) == 0, "bind");
        check(getsockname(listener, (struct sockaddr *)&address, &length) == 0, "getsockname");
        check(listen(listener, 1) == 0, "listen");
        ends[0] = socket(AF_INET, SOCK_STREAM, 0);
        check(connect(ends[0], (struct sockaddr *)&address, length) == 0, "connect");
        ends[1] = accept(listener, NULL, NULL);
        check(ends[1] >= 0, "accept");
        close_checked(listener);
    }
}

static void close_an_unrelated_unix_socket(void) {
    int p[2];
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, p) == 0, "socketpair");
    close_checked(p[0]);
    close_checked(p[1]);
}

static void run(const char *title, enum passed kind, int keep_open, enum trigger trigger) {
    int damaged = 0, shut_on_arrival = 0, no_buffer = 0, write_einval = 0, write_other = 0,
        end_of_file = 0, read_other = 0;
    for (int i = 0; i < ROUNDS; i++) {
        int ends[2], stream[2];
        make_ends(kind, ends);
        check(socketpair(AF_UNIX, SOCK_STREAM, 0, stream) == 0, "socketpair");

        send_descriptor(stream[0], ends[1]);
        if (!keep_open) close_checked(ends[1]);

        if (trigger == SAME_PROCESS) close_an_unrelated_unix_socket();
        if (trigger == OTHER_PROCESS) {
            pid_t child = fork();
            check(child >= 0, "fork");
            if (child == 0) {
                close_an_unrelated_unix_socket();
                _exit(0);
            }
            int status;
            check(waitpid(child, &status, 0) == child && status == 0, "child");
        }
        usleep(5000);  // the receiver is a little late

        int received = receive_descriptor(stream[1]);
        if (keep_open) close_checked(ends[1]);  // safe from here on

        // Its state on arrival, before anything is written to it.
        if (kind != PIPE) {
            struct socket_fdinfo info;
            check(proc_pidfdinfo(getpid(), received, PROC_PIDFDSOCKETINFO, &info, sizeof info)
                  == sizeof info, "proc_pidfdinfo");
            if (info.psi.soi_state & SOI_S_CANTRCVMORE) shut_on_arrival++;
            if (info.psi.soi_rcv.sbi_hiwat == 0) no_buffer++;
        }

        char out = 'x', in = 0;
        int ok = 0;
        if (write(ends[0], &out, 1) != 1) {
            if (errno == EINVAL) write_einval++; else write_other++;
        } else {
            struct pollfd readable = { .fd = received, .events = POLLIN };
            ssize_t count = poll(&readable, 1, 1000) == 1 ? read(received, &in, 1) : -1;
            if (count == 1 && in == out) ok = 1;
            else if (count == 0) end_of_file++;
            else read_other++;
        }
        damaged += !ok;
        close_checked(received);
        close_checked(ends[0]);
        close_checked(stream[0]);
        close_checked(stream[1]);
    }
    printf("%-58s %3d of %d damaged\n", title, damaged, ROUNDS);
    if (damaged || shut_on_arrival) {
        printf("      on arrival: CANTRCVMORE %d, receive buffer limit 0: %d\n", shut_on_arrival, no_buffer);
        printf("      write: EINVAL %d, other error %d; read: end of file %d, other %d\n",
               write_einval, write_other, end_of_file, read_other);
    }
    fflush(stdout);
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    printf("Sender closes its copy right after sendmsg:\n");
    run("  Unix datagram; this process frees a Unix socket", UNIX_DGRAM, 0, SAME_PROCESS);
    run("  Unix datagram; another process frees a Unix socket", UNIX_DGRAM, 0, OTHER_PROCESS);
    run("  Unix datagram; no extra socket freed", UNIX_DGRAM, 0, NOTHING);
    run("  TCP; this process frees a Unix socket", TCP_STREAM, 0, SAME_PROCESS);
    run("  Pipe; this process frees a Unix socket", PIPE, 0, SAME_PROCESS);
    printf("Sender closes its copy only after recvmsg has returned:\n");
    run("  Unix datagram; this process frees a Unix socket", UNIX_DGRAM, 1, SAME_PROCESS);
    run("  Unix datagram; another process frees a Unix socket", UNIX_DGRAM, 1, OTHER_PROCESS);
    run("  TCP; this process frees a Unix socket", TCP_STREAM, 1, SAME_PROCESS);
    return 0;
}
