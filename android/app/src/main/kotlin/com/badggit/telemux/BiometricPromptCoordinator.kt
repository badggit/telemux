package com.badggit.telemux

import android.app.Activity
import java.lang.ref.WeakReference

// Liveness of whatever holds an in-flight prompt. An interface (not an Activity)
// so the coordinator carries no Android dependency and stays unit-testable.
fun interface BiometricPromptOwner {
    fun isAlive(): Boolean
}

// A claim on the single prompt slot, handed out by tryBegin.
//
// Releasing is idempotent AND identity-checked: once a slot has been reclaimed
// from a dead owner, that owner's late callbacks can no longer release the slot
// its successor now holds. This is what makes "release on every exit path" safe
// without any caller having to know whether it is still the current holder.
class BiometricPromptSlot internal constructor(
    internal val owner: BiometricPromptOwner,
) {
    fun end() {
        BiometricPromptCoordinator.release(this)
    }
}

// Process-wide arbiter for BiometricPrompt: only ONE prompt may be in flight at
// a time. Two independent owners show prompts — the credential key store
// (unwrapping saved SSH secrets) and the app-lock gate — and neither knows the
// other exists, so serialising them here is what keeps two prompts from racing
// each other.
//
// The slot is deliberately NOT a bare AtomicBoolean. Every release path is an
// Activity-scoped BiometricPrompt callback, but this object outlives any
// Activity: if Android destroys the host Activity mid-prompt while the process
// survives ("Don't keep activities", or memory pressure while backgrounded), the
// callback is orphaned and no release can ever run. A bare flag would then stay
// held for the life of the process and every later wrap/unwrap would fail with
// auth_in_progress, locking the user out of their own saved SSH credentials
// until a force-stop. So the slot records WHO holds it, and a new caller may
// reclaim it once that owner is provably gone. Liveness, never a timer: a slow
// but live prompt keeps its slot for as long as it is on screen.
object BiometricPromptCoordinator {

    private val lock = Any()
    private var holder: BiometricPromptSlot? = null

    // Returns a slot, or null when a LIVE owner still holds the prompt. A slot
    // whose owner is gone is reclaimed: that owner's prompt died with its window,
    // so nothing can be on screen and handing the slot on cannot double-prompt.
    fun tryBegin(owner: BiometricPromptOwner): BiometricPromptSlot? {
        synchronized(lock) {
            if (holder?.owner?.isAlive() == true) {
                return null
            }
            val slot = BiometricPromptSlot(owner)
            holder = slot
            return slot
        }
    }

    internal fun release(slot: BiometricPromptSlot) {
        synchronized(lock) {
            if (holder === slot) {
                holder = null
            }
        }
    }
}

// Ties a prompt's lifetime to the Activity hosting it. The reference is weak so
// a wedged slot can never retain a destroyed Activity; a collected Activity is
// necessarily gone, hence not alive.
class ActivityPromptOwner(activity: Activity) : BiometricPromptOwner {

    private val activityRef = WeakReference(activity)

    override fun isAlive(): Boolean {
        val activity = activityRef.get() ?: return false
        return !activity.isDestroyed
    }
}
