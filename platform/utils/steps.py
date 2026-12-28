"""Runs the steps of an archive separately, so that one that hangs or crashes can't take the others down."""

import ctypes
import multiprocessing
import sys
import time

import psutil
from loguru import logger

PR_SET_CHILD_SUBREAPER = 36


def adopt_orphans():
    """Makes processes whose parent exits (e.g., Chrome, once chromedriver is gone) children of this
    process, so that `kill_descendants` can find them. Only Linux supports this."""
    if sys.platform == "linux":
        ctypes.CDLL(None, use_errno=True).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)


def kill_descendants():
    """Kills every process that was started by this one, directly or indirectly, and no others."""
    # Killing a process can give us new children, so we look again until there are none
    for _ in range(10):
        children = psutil.Process().children(recursive=True)
        if not children:
            return
        for child in children:
            try:
                child.kill()
            except psutil.NoSuchProcess:
                pass
        psutil.wait_procs(children, timeout=3)
    logger.warning("Some processes could not be killed")


def _child(connection, function, args):
    function(connection.send, *args)


def run_step(name: str, timeout: float, function, *args):
    """Calls `function(report, *args)` in its own process, for at most `timeout` seconds. Afterwards, the
    process and everything it started is killed.

    Returns the last value that the function passed to `report`, or `None` if there wasn't any. A step can
    report repeatedly, so that what it has finished is kept if it fails or runs out of time later on."""
    context = multiprocessing.get_context("fork")
    receiver, sender = context.Pipe(duplex=False)
    process = context.Process(target=_child, args=(sender, function, args))
    deadline = time.monotonic() + timeout
    result = None

    try:
        process.start()
        # Otherwise, we wouldn't notice that the process has exited
        sender.close()

        while receiver.poll(max(0, deadline - time.monotonic())):
            result = receiver.recv()
        logger.error(f"Ran out of time ({timeout} s): {name}")
    except EOFError:
        process.join(5)
        if process.exitcode != 0:
            logger.error(f"Failed (exit code {process.exitcode}): {name}")
    finally:
        kill_descendants()
        receiver.close()

    return result
