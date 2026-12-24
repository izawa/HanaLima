# Apple Feedback: SCM_RIGHTS で渡したソケットの受信が閉じられる（FB26106935）

**送信済み: FB26106935**（2026-12-24 13:18、個人用、デベロッパテクノロジーと SDK → macOS → Networking）。`repro.c` と sysdiagnose を添付した。経緯は docs/04 の「macOS の Unix ソケットの既知の不具合」。

以下は、送信した内容の控えである。

## Feedback Assistant の入力項目

- **プラットフォーム**: macOS
- **技術**: Networking（「Kernel」は選択肢に無い）
- **ビルド**: 別の macOS リリース（27.3.1 は選択肢に無いので、本文の先頭に書いた）
- **発生する場所**: デバイス上
- **種類**: Incorrect/Unexpected Behavior
- **再現性**: Always（下の手順で毎回）
- **添付**: `Prototypes/scm-rights-shutdown-repro/repro.c`。sysdiagnose（フォームに「必須」と出る）

英語の部分（Title 以降）を、題名の欄と説明の欄に貼った。

---

## Title

Kernel: a socket sent with SCM_RIGHTS can arrive with its receive side shut down if the sender closes its copy before the receiver calls recvmsg

## Description

Seen on macOS 27.3.1 (26C91). The build menu in Feedback Assistant doesn't list this build, so "another macOS release" is selected there.

If a process sends a socket descriptor over a Unix socket with SCM_RIGHTS and then closes its own copy, the receiver can get a descriptor whose receive side has already been shut down (SS_CANTRCVMORE, receive buffer limit 0). We see this when an unrelated Unix socket pair is created and closed, in the same process or another one, between the sender's close and the receiver's recvmsg: 200 of 200 times for a Unix datagram socket. sendmsg, close and recvmsg all succeed, so neither side is told.

For a Unix datagram socket, every write from its peer then fails with EINVAL, while the opposite direction still works. For a TCP socket, the peer's write succeeds but the receiver reads end of file instead of the data. A pipe passed the same way isn't affected.

unix(4) says "The received descriptor is a duplicate of the sender's descriptor, as if it were created with a call to dup(2)", and that descriptors awaiting delivery are closed when the destination socket is closed. Closing the sender's copy after a successful sendmsg should therefore be safe. In the reproduction, the destination socket stays open the whole time.

Impact: we hit this in an app that uses Virtualization.framework. The app hands one end of a datagram socket pair to a helper process, which carries the traffic of a VM's VZFileHandleNetworkDeviceAttachment. Now and then a VM's start hung (3 of 150 starts in one test run, 1 of 247 in another): the guest could receive, but its first transmitted frame never completed. In the two hung VMs whose sockets we inspected, the helper's socket had so_state 0x122 (CANTRCVMORE set) and a receive buffer limit of 0; in healthy VMs it had 0x102 and 4 MB. We infer that the framework couldn't write to it. The failure looks random, since the trigger can be any other process on the Mac.

## Steps to Reproduce

1. Build and run the attached file. It needs no privileges, entitlements or other files:
   `cc -Wall -o repro repro.c && ./repro`
2. It repeats this sequence 200 times for each case. The sender and the receiver are the same process here; in our app they are two processes.
   1. Create a socket pair (the one to pass) and a Unix stream socket pair (to carry it).
   2. Pass one end of the first pair using sendmsg with SCM_RIGHTS, then close the sender's copy of that end.
   3. Create and close an unrelated Unix socket pair, in this process or in a child process.
   4. Wait 5 ms and receive the descriptor using recvmsg. Read its socket state with proc_pidfdinfo.
   5. Write one byte to its peer and read it from the received descriptor.

## Expected Results

The received socket works in every case ("0 of 200 damaged"), as it does when the sender closes its copy only after recvmsg has returned.

## Actual Results

```
Sender closes its copy right after sendmsg:
  Unix datagram; this process frees a Unix socket          200 of 200 damaged
      on arrival: CANTRCVMORE 200, receive buffer limit 0: 200
      write: EINVAL 200, other error 0; read: end of file 0, other 0
  Unix datagram; another process frees a Unix socket       200 of 200 damaged
      on arrival: CANTRCVMORE 200, receive buffer limit 0: 200
      write: EINVAL 200, other error 0; read: end of file 0, other 0
  Unix datagram; no extra socket freed                      25 of 200 damaged
      on arrival: CANTRCVMORE 25, receive buffer limit 0: 25
      write: EINVAL 25, other error 0; read: end of file 0, other 0
  TCP; this process frees a Unix socket                    200 of 200 damaged
      on arrival: CANTRCVMORE 200, receive buffer limit 0: 200
      write: EINVAL 0, other error 0; read: end of file 200, other 0
  Pipe; this process frees a Unix socket                     0 of 200 damaged
Sender closes its copy only after recvmsg has returned:
  Unix datagram; this process frees a Unix socket            0 of 200 damaged
  Unix datagram; another process frees a Unix socket         0 of 200 damaged
  TCP; this process frees a Unix socket                      0 of 200 damaged
```

In every damaged round, the socket was already shut down when it arrived, before anything was written to it. The count for "no extra socket freed" varies from run to run (30 to 34 in three other runs). In that case the trigger is presumably Unix sockets freed by other processes, or by the previous round.

## Possible Cause

The source of this macOS version's kernel (xnu-13432.61.2) isn't published. We read bsd/kern/uipc_usrreq.c in the latest published version, xnu-12377.121.6, and its behavior matches what we measured:

- Freeing any Unix socket (its last reference is gone) schedules unp_gc (line 2912).
- unp_gc walks only unp_msghead, the list of files that are in flight. A file whose references all come from messages in transit (fg_count == fg_msgcount) is skipped as "not externally accessible" (lines 2607-2611). The socket whose receive buffer holds the message isn't on that list unless it is in flight itself, so nothing marks the passed file as reachable, even though a live process can still receive it.
- The second pass collects those files (lines 2705-2728) and calls sorflush on each one that is a socket (lines 2741-2746), which shuts down its receive side.

So, in that version, a socket waiting in the receive buffer of a live socket is treated as part of an unreachable cycle. We have not confirmed that macOS 27.3.1 takes the same path.

Others have run into this too. Wine reported it in March 2024 on macOS Sonoma and Monterey ("There's a race on macOS when sending socket fd with sendmsg. The fd may get broken if it's closed before recvmsg is called"): https://list.winehq.org/hyperkitty/list/wine-gitlab@list.winehq.org/message/2QA2LGN6W4BLLL6R333UBOZBSJEK7B5A/
Python's multiprocessing module waits for the receiver to acknowledge a passed descriptor only on macOS: https://github.com/python/cpython/blob/v3.13.0/Lib/multiprocessing/reduction.py

## Workaround

Keep the sender's copy open until the receiver has successfully received the descriptor. This needs an acknowledgement from the receiver, or keeping the copy for the lifetime of the connection. The latter hides the receiver's exit from the peer, because the socket stays connected.

## Configuration

- macOS 27.3.1 (26C91), Darwin 27.3.0, xnu-13432.61.2~6/RELEASE_ARM64_T6041
- Mac mini (Mac16,11), Apple silicon
- Apple clang 21.0.0 (clang-2100.5.3.3)
