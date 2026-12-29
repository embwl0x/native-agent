// Blueprint: | `page-agent+media.js` | Player admission and settlement by playback events or cancellation |

globalThis.__nativeAgentMedia = (page) => {
  const { cancelledActions, activeRuns, pageError, liveDocument, openModals, withinElement, nextTask, isEffectivelyDisabled } = page;
  async function controlMedia(message) {
    if (cancelledActions.has(message.actionId)) throw pageError("action_cancelled", "Media control was cancelled before acting.");
    if (message.operation === "seek" && (!Number.isFinite(message.seconds) || message.seconds < 0)) throw pageError("invalid_payload", "Seek requires nonnegative seconds.");
    const { elements, roots } = liveDocument();
    const modals = openModals(roots);
    const media = elements.find((element) => element.matches("audio,video") && !isEffectivelyDisabled(element)
      && (modals.length === 0 || (modals.length === 1 && withinElement(element, modals[0]))));
    if (!media) throw pageError("media_unavailable", "No audio/video element is available in this page. Read the page to locate its player.");
    const beforeTime = media.currentTime;
    let advancing = false;
    const state = (completed, reason = null) => ({ operation: message.operation, completed,
      outcome: completed ? "succeeded" : "outcome_unknown", verification: completed ? "verified" : "not_verified",
      paused: media.paused, currentTime: media.currentTime, beforeTime,
      currentTimeAdvancing: advancing, playbackStarted: message.operation === "play" && advancing, reason });

    const events = ["timeupdate", "pause", "ended", "error", "seeked"];
    return new Promise((resolve) => {
      let done = false, timer = null;
      const finish = (completed, reason) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        for (const event of events) media.removeEventListener(event, observe);
        activeRuns.delete(run);
        resolve(state(completed, reason));
      };
      const observe = (event) => {
        if (message.operation === "pause") {
          if (event.type === "pause") void nextTask().then(settlePause);
          else if (event.type === "error") finish(false, "The player reported an error before confirming the pause.");
        } else if (message.operation === "seek") {
          if (event.type === "seeked") {
            const landed = Math.abs(media.currentTime - message.seconds) < 0.1;
            finish(landed, landed ? null : `The player settled at ${media.currentTime} seconds, not the requested position.`);
          } else if (event.type === "error") finish(false, "The player reported an error before confirming the seek.");
        } else if (event.type === "timeupdate" && !media.paused && media.currentTime > beforeTime) { advancing = true; finish(true); }
        else if (["pause", "ended", "error"].includes(event.type)) finish(false, "Playback did not advance before the player stopped.");
      };
      const settlePause = () => {
        const held = media.isConnected && media.paused;
        finish(held, held ? null : "Pause was not verified: the page resumed the player or removed it.");
      };
      const run = { tabId: message.tabId, actionId: message.actionId,
        set stopReason(reason) { finish(false, reason); } };
      activeRuns.add(run);
      for (const event of events) media.addEventListener(event, observe);

      // Buffering or a background tab can hold the clock still: answer before the control deadline.
      timer = setTimeout(() => finish(false, message.operation === "seek" ? "The player did not confirm the seek within 5 seconds."
        : message.operation === "pause" ? "The player did not confirm the pause within 5 seconds."
        : `Playback did not advance within 5 seconds (paused: ${media.paused}).`), 5000);
      if (message.operation === "pause") {
        if (media.paused) void nextTask().then(settlePause);
        else media.pause();
      } else if (message.operation === "seek") media.currentTime = message.seconds;
      else void media.play().catch((error) => finish(false, `Playback was refused: ${error.message}`));
    });
  }

  return controlMedia;
};
