// Asks every SIGN_IN_CHECK_MINUTES whether this person is still signed in. If it didn't, the
// server would end the page's connection 2 minutes later (lib/cloud_scheduler_web/live_socket.ex).
// The request goes through the sign-in proxy, which may ask the sign-in service again. If they aren't, the page is loaded again, and the proxy
// shows its sign-in. Without the meta tag, nobody came through a proxy.

// The server knows the connection by this.
export const page = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte =>
  byte.toString(16).padStart(2, "0")
).join("")

export const checkSignIn = socket => {
  const every = Number(document.querySelector("meta[name='sign-in-check']")?.content)
  if (!every) return

  let asking = false
  let asked = Date.now()
  let next

  const ask = async () => {
    const answer = await fetch(`/signed-in?page=${page}`, {
      // oauth2-proxy then says 401, and doesn't start a sign-in that nobody sees.
      headers: {accept: "application/json"},
      cache: "no-store",
      redirect: "manual",
      // The other tabs wait for this one.
      signal: AbortSignal.timeout(15000),
    })
    const ended = answer.type === "opaqueredirect" || [401, 403].includes(answer.status)
    if (ended) window.location.reload()
    else if (!answer.ok) throw new Error(`The sign-in check got ${answer.status}`)
  }

  const check = async () => {
    if (asking) return
    asking = true
    asked = Date.now()
    clearTimeout(next)
    let wait = every
    try {
      // One tab at a time, so that two don't renew the same sign-in at once.
      await (navigator.locks ? navigator.locks.request("sign-in-check", ask) : ask())
    } catch {
      // No network, or the proxy or the app is being restarted. The page says so itself.
      wait = Math.min(every / 4, 10000)
    } finally {
      asking = false
      next = setTimeout(check, wait)
    }
  }

  next = setTimeout(check, every)
  // The connection ended or was refused, and the browser doesn't say why.
  socket.onClose(check)
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden && Date.now() - asked > every) check()
  })
}
