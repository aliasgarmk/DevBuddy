# DevBuddy

A minimalist local port router. Run all your services on different ports and access them through a single entry point — DevBuddy routes requests to the right service based on the URL pattern.

```
Your browser / curl / Postman
        |
        v
http://localhost:7000          <-- one port for everything
        |
        +-- /auth      --> http://localhost:8080   (Auth API)
        +-- /api       --> http://localhost:8081   (Backend API)
        +-- /login     --> http://localhost:5173   (React App)
        +-- /          --> http://localhost:5173   (React fallback)
```

---

## Installation

### Windows

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

The installer will:
1. Install Go automatically (via winget or Chocolatey) if not present
2. Build `devbuddy.exe`
3. Copy it to `%LOCALAPPDATA%\DevBuddy\` and add that folder to your PATH
4. Optionally register a Task Scheduler entry so DevBuddy starts at login
5. Optionally start DevBuddy immediately

### macOS

```bash
bash install.sh
```

The installer will:
1. Install Go via Homebrew if not present
2. Build the `devbuddy` binary
3. Copy it to `/usr/local/bin/`
4. Optionally create a launchd LaunchAgent so DevBuddy starts at login and restarts on crash
5. Optionally start DevBuddy immediately

### Linux

```bash
bash install.sh
```

The installer will:
1. Install Go via `apt` / `dnf` / `yum` / `pacman` / `zypper`, or download directly from go.dev if no package manager is found
2. Build the `devbuddy` binary
3. Copy it to `/usr/local/bin/`
4. Optionally create a systemd user service so DevBuddy starts at login
5. Optionally start DevBuddy immediately

### Manual (any platform with Go installed)

```bash
git clone <repo-url>
cd DevBuddy
go build -o devbuddy .   # produces devbuddy.exe on Windows
./devbuddy
```

---

## Running DevBuddy

```bash
# Start on the default port (7000)
devbuddy

# Start on a custom port
devbuddy -port 9000
```

Startup output:

```
DevBuddy v0.1.0
  Proxy  → http://localhost:7000
  Web UI → http://localhost:7000/__devbuddy__/
  Config → devbuddy.json
```

DevBuddy saves its configuration to `devbuddy.json` in whichever directory you run it from. Keep this consistent across restarts so your routes persist.

---

## Configuring Routes

Open the web UI in your browser:

```
http://localhost:7000/__devbuddy__/
```

### Adding a route

Fill in the three fields and click **Add Route** (or press Enter):

| Field | Description | Example |
|---|---|---|
| URL Pattern | The path prefix to match | `/auth` |
| Target Port | The local port to forward to | `8080` |
| Label | Friendly name (optional) | `Auth API` |

### Removing a route

Click the **Delete** button next to any route in the table.

### How matching works

DevBuddy uses **longest prefix matching**. Given these routes:

| Pattern | Port |
|---|---|
| `/api` | 8080 |
| `/api/payments` | 8082 |

A request to `/api/payments/confirm` matches `/api/payments` (longer), not `/api`.

---

## Things to Know Before Setting Up

These are the most common issues encountered when routing real services through DevBuddy.

### 1. Every service needs its own rule — including API backends

The most common mistake is only adding rules for frontend apps and forgetting the backend API.

When you submit a login form, the browser POSTs to something like `/auth/login`. If that path has no rule, DevBuddy tries to route it using the page's Referer header — which sends the API call to the frontend server. The frontend returns a 401 or 404.

**Always add a rule for every backend API prefix:**

```
/auth    --> 8080   (Auth service)
/api     --> 8081   (Backend API)
/login   --> 5173   (React frontend)
/        --> 5173   (React fallback — catches everything else)
```

### 2. React / Vite apps need a `/` catch-all rule

A React app at `/login` loads HTML from `/login`, but the browser then fetches:
- `/@vite/client`
- `/src/main.jsx`
- `/@react-refresh`
- `/node_modules/.vite/deps/react.js`
- `/assets/index-abc123.js`

None of these paths start with `/login`, so they get a 404 unless you add a catch-all:

```
Pattern: /    Port: 5173    Label: React fallback
```

Longest-prefix matching ensures `/login` and `/auth` still win for their specific paths. The `/` rule only handles everything else.

**Multiple React apps** work the same way — DevBuddy uses the browser's `Referer` header and an internal path cache to know which port previously served `/@vite/client` or `/src/App.jsx`, so assets are automatically routed to the correct app. No configuration needed beyond having a `/` catch-all.

### 3. Login redirects stay inside the proxy automatically

After a successful login, backends typically redirect:
```
302 Location: http://localhost:8080/dashboard
```

Without intervention, the browser would follow that URL directly to port 8080, bypassing DevBuddy. DevBuddy automatically rewrites `Location` headers in responses to keep redirects inside the proxy:
```
302 Location: http://localhost:7000/dashboard   ✓
```

This requires no configuration — it happens for every proxied response.

### 4. CORS is handled automatically

When requests go through DevBuddy, the browser sends `Origin: http://localhost:7000`. If your backend's CORS config only allows its own port or the frontend's port, requests will be rejected.

DevBuddy rewrites the `Origin` and `Referer` request headers to match the target service's port before forwarding, so the backend always sees a familiar origin. No changes to your backend CORS config are needed.

### 5. Session cookies work, but check the cookie path

Cookies are set by the backend on `localhost`. Since all traffic goes through `localhost:7000`, cookies are shared across all services — which is what you want for auth flows.

However, if a cookie is set with an explicit `Path=/api`, it will only be sent on `/api/*` requests. If your frontend at `/login` needs to send an auth cookie to `/auth/login`, make sure the backend sets the cookie with `Path=/` (or the appropriate common prefix).

### 6. WebSocket / HMR works out of the box

Vite's Hot Module Replacement uses WebSocket connections. DevBuddy proxies WebSocket upgrades automatically — no extra config needed. Your frontend will hot-reload as normal when you change source files.

### 7. The `/__devbuddy__` path is reserved

Any request to a path starting with `/__devbuddy__` is handled by DevBuddy itself (web UI and API). Do not configure services that use this prefix.

---

## Example Setup: Auth + React Frontend

Say you have:

| Service | Port | What it does |
|---|---|---|
| Auth API | 8080 | Handles `/auth/login`, `/auth/logout`, `/auth/refresh` |
| Backend API | 8081 | Handles `/api/**` |
| React frontend | 5173 | Vite dev server serving the UI |

Configure these routes in the DevBuddy UI:

```
/auth    --> 8080   (Auth API)
/api     --> 8081   (Backend API)
/        --> 5173   (React App)
```

Now everything goes through `http://localhost:7000`:

```bash
curl http://localhost:7000/auth/login      # --> Auth API on 8080
curl http://localhost:7000/api/users       # --> Backend on 8081
open http://localhost:7000/               # --> React app on 5173
```

The React app's assets (`/@vite/client`, `/src/**`, etc.) are automatically routed to 5173 via the `/` rule.

---

## Terminal Logs

DevBuddy prints every proxied request to stdout so you can see exactly what's happening:

```
2026/03/13 05:37:02 GET /login              -> :5173          [304]
2026/03/13 05:37:02 GET /@vite/client       -> :5173 (via /login)  [304]
2026/03/13 05:37:02 GET /src/App.jsx        -> :5173 (via /@vite/client)  [304]
2026/03/13 05:37:16 POST /auth/login        -> :8080          [200]
2026/03/13 05:37:16 GET /.well-known/...    no match          [404]
```

- `-> :5173` — direct rule match
- `-> :5173 (via /login)` — routed via Referer header (no direct rule for this path)
- `no match` — no rule covers this path; add one in the UI if needed

---

## Configuration File

Routes are stored in `devbuddy.json` next to where you run the binary:

```json
{
  "proxy_port": 7000,
  "rules": [
    { "id": "lrk9x2z1", "pattern": "/auth",  "port": 8080, "label": "Auth API" },
    { "id": "m4t7y8q0", "pattern": "/api",   "port": 8081, "label": "Backend API" },
    { "id": "p2r5s9t3", "pattern": "/",      "port": 5173, "label": "React App" }
  ]
}
```

You can edit this file directly — restart DevBuddy to pick up manual changes.

---

## Building for All Platforms (Developers)

Requires Go and `make`:

```bash
# Build for the current platform only
make build

# Build binaries for all platforms into dist/
make dist
```

Output in `dist/`:

```
devbuddy-windows-amd64.exe
devbuddy-darwin-amd64        (Intel Mac)
devbuddy-darwin-arm64        (Apple Silicon)
devbuddy-linux-amd64
devbuddy-linux-arm64         (Raspberry Pi / ARM servers)
```

---

## Uninstalling

### Windows

```powershell
Stop-Process -Name devbuddy -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName DevBuddy -Confirm:$false
Remove-Item -Recurse -Force "$env:LOCALAPPDATA\DevBuddy"
$p = [System.Environment]::GetEnvironmentVariable('Path', 'User')
[System.Environment]::SetEnvironmentVariable('Path', ($p -replace ';[^;]*DevBuddy[^;]*', ''), 'User')
```

### macOS

```bash
launchctl unload ~/Library/LaunchAgents/com.devbuddy.plist 2>/dev/null
rm -f ~/Library/LaunchAgents/com.devbuddy.plist
rm -f /usr/local/bin/devbuddy
rm -rf ~/.config/devbuddy
```

### Linux

```bash
systemctl --user stop devbuddy
systemctl --user disable devbuddy
rm -f ~/.config/systemd/user/devbuddy.service
systemctl --user daemon-reload
sudo rm -f /usr/local/bin/devbuddy
rm -rf ~/.config/devbuddy
```

---

## Troubleshooting

**Port already in use**
```
listen tcp :7000: bind: address already in use
```
Run DevBuddy on a different port: `devbuddy -port 9000`

---

**Login form submits but gets 401 or 404**

Your API endpoint has no direct rule. DevBuddy fell back to the Referer and sent the POST to the frontend server. Add a rule for your API prefix (e.g. `/auth` → `8080`). Check the terminal log to see where the request actually went.

---

**Assets 404 after loading a React app**

Add a `/` catch-all rule pointing to the frontend port. See [React / Vite apps need a `/` catch-all rule](#2-react--vite-apps-need-a--catch-all-rule).

---

**No route matched**

DevBuddy returns a plain-text 404 with a link to the UI. Add the missing route in the web UI or check the terminal log for the exact path that wasn't matched.

---

**Upstream error (502)**

The target service isn't running on the configured port. Start the backend service first, then retry.

---

**Routes not persisting after restart**

DevBuddy reads `devbuddy.json` from its working directory. Always start it from the same directory, or use the service setup (Task Scheduler / launchd / systemd) so the working directory is fixed.

---

**Chrome DevTools request getting 404**

```
GET /.well-known/appspecific/com.chrome.devtools.json  no match  [404]
```

This is Chrome automatically probing for DevTools configuration. It is harmless — ignore it.
