import { useState, useRef, useEffect, useCallback } from 'react'
import type { StreamEvent } from '../types'

// Polling interval in ms — balances responsiveness with server load
const POLL_INTERVAL = 1500
// Memory cap to prevent unbounded growth in long-running streams
const MAX_EVENTS = 10_000
// Bound the cold-load payload (dashboard-perf 2026-06-02 #5): on the first
// (offset 0) poll the server is asked to return only the trailing
// INITIAL_TAIL_BYTES of the stream instead of re-parsing a multi-MB file.
// Subsequent polls advance the byte offset and stream deltas as before.
//
// Session-viewer fix 2026-07-18: the tail alone silently HID everything
// before the last 256KiB — a 2.7MB autopilot stream rendered only its
// final ~10%, so the operator saw "the session since the dashboard
// restarted" instead of the full worktree-build → finalize history.
// When the first response's offset proves history was skipped
// (offset > INITIAL_TAIL_BYTES), the next tick issues ONE offset=0
// re-read with no tail and REPLACES the event list. The tail paint
// stays instant; full history follows ≤1 poll interval later.
const INITIAL_TAIL_BYTES = 262_144 // 256 KiB
// 5 consecutive empty polls (~7.5s) marks the stream as inactive
const CONSECUTIVE_EMPTY_THRESHOLD = 5

export interface KeyedStreamEvent extends StreamEvent {
  _seq: number
}

export interface StreamState {
  events: KeyedStreamEvent[]
  isLive: boolean
  hasStream: boolean | null
}

/**
 * Generic byte-offset NDJSON stream polling hook.
 *
 * Callers provide a base URL (without `offset`); the hook appends
 * `&offset=${currentOffset}` on each poll cycle.
 *
 * When `baseUrl` is `null`, polling is disabled (idle state).
 */
export function useStreamPolling(baseUrl: string | null): StreamState {
  const offsetRef = useRef(0)
  const eventsRef = useRef<KeyedStreamEvent[]>([])
  const seqRef = useRef(0)
  const [displayEvents, setDisplayEvents] = useState<KeyedStreamEvent[]>([])
  const [isLive, setIsLive] = useState(false)
  const [hasStream, setHasStream] = useState<boolean | null>(null)
  const consecutiveEmptyRef = useRef(0)
  const backfillPendingRef = useRef(false)

  const reset = useCallback(() => {
    offsetRef.current = 0
    eventsRef.current = []
    seqRef.current = 0
    consecutiveEmptyRef.current = 0
    backfillPendingRef.current = false
    setDisplayEvents([])
    setIsLive(false)
    setHasStream(null)
  }, [])

  // Reset when baseUrl changes — setState in cleanup is the recommended
  // pattern for resetting state tied to an effect's dependencies.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { reset() }, [baseUrl, reset])

  useEffect(() => {
    if (!baseUrl) return

    let cancelled = false
    let inFlight = false
    const controller = new AbortController()

    const separator = baseUrl.includes('?') ? '&' : '?'

    const poll = async () => {
      /* Skip if a previous poll is still awaiting its response —
         without this guard the 1500ms interval can re-enter poll()
         before offsetRef.current is advanced, both fetches return the
         same byte range, and eventsRef.concat duplicates every event.
         Observed on cold-cache first mount with multi-hundred-kB
         streams (see C5a.11). */
      if (inFlight) return
      inFlight = true
      try {
        const isBackfill = backfillPendingRef.current
        const wasInitialTail = !isBackfill && offsetRef.current === 0
        const requestOffset = isBackfill ? 0 : offsetRef.current
        const tailParam = wasInitialTail ? `&tail=${INITIAL_TAIL_BYTES}` : ''
        const res = await fetch(
          `${baseUrl}${separator}offset=${requestOffset}${tailParam}`,
          { signal: controller.signal },
        )
        if (cancelled) return

        if (res.status === 404) {
          setHasStream(false)
          return
        }
        if (!res.ok) return

        const data = await res.json()
        if (cancelled) return

        setHasStream(true)
        const rawEvents: StreamEvent[] = data.events
        offsetRef.current = data.offset
        if (isBackfill) backfillPendingRef.current = false
        if (wasInitialTail && data.offset > INITIAL_TAIL_BYTES) {
          // The tail skipped history — re-read the whole stream on the
          // next tick and replace the event list (see INITIAL_TAIL_BYTES
          // comment). Flag survives a failed backfill attempt, so it
          // simply retries on the following tick.
          backfillPendingRef.current = true
        }

        if (isBackfill) {
          // Full re-read replaces the tail-derived list wholesale;
          // seq keeps increasing so React keys stay unique across the
          // swap. An interleaved live append is already contained in
          // this response (it read to EOF), so nothing is lost.
          const keyed = rawEvents.map((e) => ({ ...e, _seq: seqRef.current++ }))
          eventsRef.current =
            keyed.length > MAX_EVENTS ? keyed.slice(-MAX_EVENTS) : keyed
          setDisplayEvents([...eventsRef.current])
          if (rawEvents.length > 0) {
            consecutiveEmptyRef.current = 0
            setIsLive(true)
          }
        } else if (rawEvents.length > 0) {
          consecutiveEmptyRef.current = 0
          const keyed = rawEvents.map((e) => ({ ...e, _seq: seqRef.current++ }))
          eventsRef.current = eventsRef.current.concat(keyed)
          if (eventsRef.current.length > MAX_EVENTS) {
            eventsRef.current = eventsRef.current.slice(-MAX_EVENTS)
          }
          setDisplayEvents([...eventsRef.current])
          setIsLive(true)
        } else {
          consecutiveEmptyRef.current++
          if (consecutiveEmptyRef.current >= CONSECUTIVE_EMPTY_THRESHOLD) {
            setIsLive(false)
          }
        }
      } catch {
        // Ignore fetch errors and aborts silently
      } finally {
        inFlight = false
      }
    }

    const id = setInterval(poll, POLL_INTERVAL)
    poll()

    return () => {
      cancelled = true
      controller.abort()
      clearInterval(id)
    }
  }, [baseUrl])

  return { events: displayEvents, isLive, hasStream }
}
