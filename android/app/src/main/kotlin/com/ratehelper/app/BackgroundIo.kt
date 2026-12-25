package com.ratehelper.app

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Runs blocking ContentResolver / file / archive work on one background
 * thread and answers each MethodChannel.Result exactly once, on the main
 * thread.
 *
 * Every public method must be called on the main thread. The in-flight set
 * is touched only there, so it needs no locking: a job's reply is posted
 * back to the main thread and applied only if [shutdown] has not already
 * answered that call.
 */
internal class BackgroundIo {

    private class Job(val result: MethodChannel.Result, val cancelValue: Any?)

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val inFlight = mutableSetOf<Job>()
    private var shutDown = false

    /**
     * Runs [work] off the main thread and replies with its value.
     * [failureValue] answers when [work] throws or the executor refuses the
     * job; [cancelValue] answers when the activity goes away first.
     */
    fun execute(
        result: MethodChannel.Result,
        cancelValue: Any?,
        failureValue: Any?,
        work: () -> Any?,
    ) {
        executeThen(result, cancelValue, failureValue, work) { it }
    }

    /**
     * Like [execute], but [onMain] turns the background value into the reply
     * on the main thread (e.g. to call startActivity). [onMain] is skipped
     * when the call was already answered by [shutdown].
     */
    fun <T> executeThen(
        result: MethodChannel.Result,
        cancelValue: Any?,
        failureValue: Any?,
        work: () -> T,
        onMain: (T) -> Any?,
    ) {
        if (shutDown) {
            safeReply(result, cancelValue)
            return
        }
        val job = Job(result, cancelValue)
        inFlight += job
        try {
            executor.execute {
                val value: Result<T> = try {
                    Result.success(work())
                } catch (t: Throwable) {
                    Result.failure(t)
                }
                mainHandler.post {
                    // Already answered by shutdown().
                    if (!inFlight.remove(job)) return@post
                    val reply = try {
                        if (value.isSuccess) onMain(value.getOrThrow()) else failureValue
                    } catch (t: Throwable) {
                        failureValue
                    }
                    safeReply(result, reply)
                }
            }
        } catch (e: Exception) {
            // RejectedExecutionException after shutdown, or similar.
            if (inFlight.remove(job)) safeReply(result, failureValue)
        }
    }

    /**
     * From Activity.onDestroy, while the engine is still attached: answers
     * every call still in flight with its cancel value and stops the thread.
     * Late background results are then dropped.
     */
    fun shutdown() {
        shutDown = true
        val pending = inFlight.toList()
        inFlight.clear()
        pending.forEach { safeReply(it.result, it.cancelValue) }
        executor.shutdownNow()
    }

    private fun safeReply(result: MethodChannel.Result, value: Any?) {
        runCatching { result.success(value) }
    }
}
