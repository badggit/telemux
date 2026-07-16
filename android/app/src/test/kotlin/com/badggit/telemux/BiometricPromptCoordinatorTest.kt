package com.badggit.telemux

import org.junit.After
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

// The coordinator is a process-wide singleton, so tests must not leak the slot
// into each other. Tear-down releases every slot handed out via `begin`, which
// uses only slot identity — never reclaim — so isolation does not depend on the
// logic under test and a broken reclaim fails its own test instead of cascading.
class BiometricPromptCoordinatorTest {

    private class FakeOwner(var alive: Boolean = true) : BiometricPromptOwner {
        override fun isAlive(): Boolean = alive
    }

    private val slots = mutableListOf<BiometricPromptSlot>()

    private fun owner(): FakeOwner = FakeOwner()

    private fun begin(owner: BiometricPromptOwner): BiometricPromptSlot? =
        BiometricPromptCoordinator.tryBegin(owner)?.also(slots::add)

    @After
    fun releaseCoordinator() {
        slots.forEach { it.end() }
        slots.clear()
    }

    @Test
    fun `a live owner excludes a second begin`() {
        assertNotNull(begin(owner()))

        assertNull(begin(owner()))
    }

    @Test
    fun `end releases the slot for the next caller`() {
        begin(owner())!!.end()

        assertNotNull(begin(owner()))
    }

    @Test
    fun `end is idempotent`() {
        val slot = begin(owner())!!
        slot.end()
        slot.end()

        assertNotNull(begin(owner()))
    }

    // The FAIL-1 pin: an Activity destroyed mid-prompt orphans its callback, so
    // no release ever runs. Without reclaim the slot would stay held for the life
    // of the process and every later wrap/unwrap would fail auth_in_progress,
    // locking the user out of their credentials until a force-stop.
    @Test
    fun `a slot held by a dead owner is reclaimed`() {
        val stranded = FakeOwner()
        assertNotNull(begin(stranded))

        stranded.alive = false

        assertNotNull(begin(owner()))
    }

    // The anti-timeout pin: reclaim keys off owner liveness, never elapsed time,
    // so a prompt that is merely slow — still live, still on screen — can never
    // be handed to a second caller, which would put two prompts up at once.
    @Test
    fun `a slow but live prompt keeps its slot`() {
        assertNotNull(begin(owner()))

        repeat(100) {
            assertNull(begin(owner()))
        }
    }

    // Release is identity-checked, not a bare flag flip: the stranded owner's
    // late callback must not free the slot its successor now holds.
    @Test
    fun `a stale release cannot free a slot reclaimed by a later owner`() {
        val stranded = FakeOwner()
        val strandedSlot = begin(stranded)!!
        stranded.alive = false
        val successorSlot = begin(owner())!!

        strandedSlot.end()

        assertNull(begin(owner()))
        successorSlot.end()
        assertNotNull(begin(owner()))
    }
}
