# VolvoApp – SoC proof of concept

.NET console app that logs in to the Volvo Cars API and prints battery SoC, range, charging state and target level for your Volvo.

## Volvo Developer Portal setup
1. Sign in at https://developer.volvocars.com with your Volvo ID.
2. Create an application and add an HTTPS redirect URI. The portal rejects localhost; `https://oauth.pstmn.io/v1/callback` works (any HTTPS URL you register is fine, the page may 404).
3. Under **Publish application**, select the **Connected Vehicle API** and **Energy API** (required before the keys and scopes work).
4. Copy the **VCC API key**, **Client ID** and **Client Secret**.

## Configure secrets (stored outside the repo)
```
cd src\VolvoSoc.Console
dotnet user-secrets set "Volvo:ClientId" "<client id>"
dotnet user-secrets set "Volvo:ClientSecret" "<client secret>"
dotnet user-secrets set "Volvo:VccApiKey" "<vcc api key>"
dotnet user-secrets set "Volvo:RedirectUri" "https://oauth.pstmn.io/v1/callback"   # must exactly match the portal; this is the default
dotnet user-secrets set "Volvo:Vin" "<your VIN>"   # optional; skips the vehicle list call (needed if conve:vehicle_relation isn't granted)
```

## Run
```
dotnet run --project src\VolvoSoc.Console            # status (logs in on first run)
dotnet run --project src\VolvoSoc.Console -- login   # force new login
dotnet run --project src\VolvoSoc.Console -- logout  # delete stored tokens
dotnet run --project src\VolvoSoc.Console -- check   # probe the authorize URL (no login)
dotnet run --project src\VolvoSoc.Console -- climate start   # start pre-climatisation (climate stop to stop)
dotnet run --project src\VolvoSoc.Console -- doors   # raw door/lock and window values
dotnet run --project src\VolvoSoc.Console -- flash   # flash the exterior lights
```
Login is manual: the app opens the authorize URL, you log in, the browser lands on the redirect URL (the page may 404), and you paste the full URL from the address bar (or just the code) into the console. The `state` value is validated. If the redirect URI is a plain `http://localhost` or `http://127.0.0.1` address, the app instead listens on it automatically.

Tokens are stored in `%LOCALAPPDATA%\VolvoApp\tokens.json` and refreshed automatically.

Volvo ID has migrated to a new IAM (Keycloak). New clients (`vid-…`) authenticate at `https://auth.volvocars.com/realms/volvocars/protocol/openid-connect/auth` and `/token`; legacy `dc-…` clients still use `https://volvoid.eu.volvocars.com/as/...`. The app picks the endpoint from the client id prefix and uses PKCE (S256) plus client_secret_basic.

Scopes default to `openid energy:state:read conve:climatization_start_stop conve:doors_status conve:windows_status conve:honk_flash conve:lock_status location:read`. The scopes a client may request are fixed by what was ticked under **Publish application** and can't be changed afterwards; to add one, create a new application. `/doors` (doors + central lock) needs `conve:lock_status` as well as `conve:doors_status`, otherwise it returns 403 and lock and door state show as unknown. Override with `Volvo:Scopes` (space-separated), e.g. add `conve:vehicle_relation` if it's enabled for your client. Without that scope the vehicle list call fails, so set `Volvo:Vin`. `login` prints the authorize request (client id masked) and troubleshooting hints; `check` requests the authorize URL once (no redirect) and reports whether Volvo rejects it (e.g. `error=invalid_scope`).

The API returns the last known cloud state, which can lag when the car sleeps.

## Watch proxy (`src\VolvoSoc.Proxy`)
ASP.NET Core minimal API that holds the Volvo tokens and exposes a tiny endpoint for the Garmin watch. Shared code lives in `src\VolvoSoc.Core`. It uses the same user-secrets as the console app, plus an API key:
```
dotnet user-secrets set "Proxy:ApiKey" "<random string, 16+ chars>" --project src\VolvoSoc.Console
dotnet run --project src\VolvoSoc.Proxy --launch-profile https
curl -H "X-Api-Key: <key>" https://localhost:7068/soc
```
Response (about 110 bytes; `"stale":true` is added when Volvo is unreachable and cached data is served):
```json
{"soc":83,"rangeKm":260,"charging":"IDLE","connected":false,"target":90,"updatedAt":"2026-12-05T13:07:51+00:00"}
```
- Auth: `X-Api-Key` header (or `?key=`), compared in constant time. 401 otherwise. `GET /health` needs no key.
- Volvo data is cached in memory for `Proxy:CacheMinutes` (default 5). `/soc` is limited to 30 requests/min (429).
- Tokens: seed by running the console `login`, which writes `tokens.json`; the proxy reads `Volvo:TokenPath` (default `%LOCALAPPDATA%\VolvoApp\tokens.json`), refreshes it and saves rotated refresh tokens atomically. It never starts an interactive login; if the refresh token expires, re-run the console `login` and re-upload.
- In hosting, set the same values as environment variables (`Volvo__ClientId`, `Volvo__ClientSecret`, `Volvo__VccApiKey`, `Volvo__Vin`, `Volvo__TokenPath`, `Proxy__ApiKey`, `Proxy__CommandKey`).

### Climatisation (`/climate`)
```
dotnet user-secrets set "Proxy:CommandKey" "<another random string, 16+ chars>" --project src\VolvoSoc.Console
curl -H "X-Api-Key: <key>" "https://localhost:7068/climate?lat=59.91&lon=10.75"
curl -X POST -H "X-Api-Key: <key>" -H "X-Command-Key: <command key>" https://localhost:7068/climate/start   # or /climate/stop
```
```json
{"state":"on","minutesLeft":24,"endsAt":"…","lastCommand":"start","lastCommandAt":"…","lastResult":"COMPLETED","outdoorC":1.2,"estimated":true}
```
- Needs the `conve:climatization_start_stop` scope, so do a new `login` (and re-seed the cloud token) after upgrading.
- The Volvo v2 API can't report whether climatisation is running. `state` is an estimate: `on` for `Proxy:ClimateMinutes` (default 30) after a successful start, `off` after a successful stop or when the time runs out. Starting or stopping from the Volvo app or the car isn't seen. State is kept in `climate.json` next to `tokens.json`.
- Commands are asynchronous: `POST` returns 202 (`starting`/`stopping`) and the car's answer (10–60 s) shows up in `GET /climate` as `lastResult` (`COMPLETED`, `REJECTED`, `CAR_OFFLINE`, `TIMEOUT`, `FORBIDDEN`, `ERROR`). 409 means a command is already running.
- Security: commands need both `X-Api-Key` and `X-Command-Key` (403 otherwise; 503 if `Proxy:CommandKey` isn't set), POST only, at most one per 30 s and 10 per hour (429), a repeated start within 60 s is ignored, and every command is logged with the caller's IP.
- Outdoor temperature comes from MET Norway's locationforecast (yr) for the car's own position (Volvo Location API, scope `location:read`, cached 5 minutes in memory only), rounded to 2 decimals (~1 km) and cached for 30 minutes. If the position can't be fetched (missing scope, API error) it falls back to the `lat`/`lon` sent by the watch, then the last stored watch position. Coordinates are never logged.

### Status and flash (`/status`, `/flash`)
```
curl -H "X-Api-Key: <key>" https://localhost:7068/status
curl -X POST -H "X-Api-Key: <key>" -H "X-Command-Key: <command key>" https://localhost:7068/flash
```
```json
{"locked":true,"openDoors":[],"openWindows":["sunroof"],"updatedAt":"…","lastFlashAt":null,"lastFlashResult":null}
```
- `GET /status` reads Connected Vehicle `/doors` and `/windows` in parallel and caches the result for 60 s. `openDoors`/`openWindows` list Volvo keys whose value is `OPEN` or `AJAR`; a list is `null` if that call failed. `locked` comes from `centralLock` in `/doors` (`null` if missing or unknown). Needs `conve:doors_status` and `conve:windows_status`.
- `GET /info` returns `model`, `modelYear`, `vin`, `batteryKwh` (Connected Vehicle `/vehicles/{vin}`, cached 6 h; it needs `conve:vehicle_relation`, and without that scope it returns 403, so `model` falls back to `Proxy:ModelName` (default "XC40 Recharge") and `vin` to `Volvo:Vin`), `updatedAt` (car's last energy timestamp), `proxyVersion` (`1.2.<build>`: base version in `InfoService.BaseVersion` plus the GitHub Actions run number, passed as the `BUILD_NUMBER` build arg; `1.2.0-dev` locally), `proxyCommit` (short `GIT_SHA`) and `api`. Same API key and rate limit as the other reads.
- `POST /flash` flashes the exterior lights (`conve:honk_flash`) and waits for the car's answer: 200 `{"result":"COMPLETED"}`, or 502 with another `result` (`REJECTED`, `CAR_OFFLINE`, `TIMEOUT`, `FORBIDDEN`, `ERROR`). Same command key, rate limits and logging as the climate commands (separate counters).

## Deploy the proxy to Azure Container Apps
The image is built by GitHub Actions (`.github/workflows/proxy-image.yml`) and published to `ghcr.io/ketilring/volvosoc-proxy` (make the package public once under GitHub → Packages → Package settings). Local test: `docker --context desktop-linux build -t volvosoc-proxy .`

1. `az login` (and `az extension add --name containerapp --upgrade`).
2. Seed a **separate** Volvo session for the cloud, so the console and the proxy don't share a rotating refresh token:
   ```
   $env:Volvo__TokenPath = "$env:TEMP\tokens.azure.json"
   dotnet run --project src\VolvoSoc.Console -- login
   ```
3. Deploy (reads secrets from user-secrets, uploads the seed token, prints the URL):
   ```
   .\deploy\azure-deploy.ps1 -SeedTokens "$env:TEMP\tokens.azure.json"
   Remove-Item "$env:TEMP\tokens.azure.json"
   ```
Resources (northeurope): resource group `rg-volvoapp`, storage account `stvolvoapp<hash>` with Azure Files share `volvodata` (1 GiB, mounted at `/data`), Container Apps environment `cae-volvoapp` (no Log Analytics) and app `volvosoc-proxy` (0.25 vCPU / 0.5 GiB, 0–1 replicas, external HTTPS ingress on `*.azurecontainerapps.io`). Secrets are Container App secrets referenced by env vars.

To re-seed later: `az storage file upload --account-name <account> --share-name volvodata --source <tokens.json> --path tokens.json`, then restart (`az containerapp revision restart -g rg-volvoapp -n volvosoc-proxy --revision <name>`) or let it scale to zero. Logs: `az containerapp logs show -g rg-volvoapp -n volvosoc-proxy --follow`. Remove everything: `az group delete -n rg-volvoapp`.

## Tray app (`src\VolvoSoc.Tray`)
Windows notification-area icon (WinForms, `net11.0-windows`) that reads the Azure proxy's `/soc`, so the PC needs no Volvo tokens.
```
dotnet run --project src\VolvoSoc.Tray
dotnet publish src\VolvoSoc.Tray -c Release -r win-x64 --self-contained false -o publish\tray   # VolvoSocTray.exe
powershell -ExecutionPolicy Bypass -File deploy\install-tray.ps1   # install to %LOCALAPPDATA%\Programs\VolvoSoc.Tray, start at login, launch
```
- First run opens **Settings**: proxy URL (e.g. `https://volvosoc-proxy.<id>.northeurope.azurecontainerapps.io`) and the `Proxy:ApiKey`. They are saved in `%APPDATA%\VolvoApp\tray.json`, with the key encrypted using Windows DPAPI for the current user.
- The icon shows the SoC number, with the background colour following the level (red < 20, yellow < 50, green) and a yellow dot while charging. The tooltip shows SoC, range and charging status.
- Left-click opens a popup with SoC, charging status, cable state, range, target, and the time the car last updated. It refreshes if the data is older than 5 minutes.
- Right-click menu (Norwegian UI): Oppdater, Innstillinger …, Start med Windows (writes `HKCU\...\Run`), Avslutt. All user-facing text and date/number formats are Norwegian (nb-NO).
- It refreshes every 15 minutes (configurable, minimum 5) and pauses while the PC is locked or asleep. The first call after the proxy has scaled to zero can take 20–40 s, so the HTTP timeout is 90 s.
- After wake or when the network comes back it refreshes (if the data is old or the last call failed). Errors never show the .NET error dialog or end the app; they are logged to `%LOCALAPPDATA%\VolvoApp\tray.log` (rolled at 512 KB to `tray.log.1`) together with start, suspend/resume, network changes and exit. The app registers with Windows Restart Manager so it is restarted after a crash or update.

## Garmin widget (`garmin/`)
Connect IQ widget for the fēnix 7X Pro. The glance shows SoC and charging status. Opening it shows the detail view (SoC, charging status, cable, range, target, car update time) and fetches fresh data; press START to refresh. All text is Norwegian.
- Tooling: JDK 17, Connect IQ SDK Manager (SDK + `fenix7xpro` device), and the VS Code "Monkey C" extension. A developer key is required at `%USERPROFILE%\.garmin\developer_key.der`. Keep it safe: updates to a sideloaded app must be signed with the same key.
- `garmin\build.ps1` writes the git-ignored `garmin\resources\secrets\properties.xml`. It takes the proxy URL from `%APPDATA%\VolvoApp\tray.json` and the API and command keys from user-secrets `Proxy:ApiKey` and `Proxy:CommandKey`, then builds `garmin\bin\VolvoSoc.prg`. Sideloaded apps can't be configured from Garmin Connect, so the URL and keys are compiled in.
```
powershell -ExecutionPolicy Bypass -File garmin\build.ps1           # build
powershell -ExecutionPolicy Bypass -File garmin\build.ps1 -Sim      # build + run in the simulator
powershell -ExecutionPolicy Bypass -File garmin\build.ps1 -Deploy   # build + copy to a USB-connected watch (GARMIN\Apps)
```
- Manual sideload: connect the watch over USB, copy `VolvoSoc.prg` to `GARMIN\Apps`, then disconnect. The widget appears in the glance list.
- A background temporal event fetches `/soc` every 15 minutes for the glance; background runs are limited to about 30 s. If the proxy is cold (20–40 s), that run can time out. It retries once immediately, since the first request has woken the proxy; otherwise the next run or opening the widget fills in the data. The detail view retries timeouts and 502/503/504 up to twice, 3 s apart ("Vekker proxyen …").
- Error texts tell the paths apart: "Tidsavbrudd mot telefonen (-2/-3)" means the watch↔phone Bluetooth link timed out, "Tidsavbrudd mot proxyen (-300)" means the phone's HTTP request to the proxy timed out, and "Ingen telefon (Bluetooth)" (-104) means the phone isn't connected.
- **Pages:** Batteri → Klima → Status → Info, wrapping around in both directions like Garmin's own widgets. UP/DOWN or swipe change page and never send commands; header and bottom status line sit at the same y on every page. Small page dots along the left edge (current page filled white) stand still during the slide, stay about 1.5 s, then slide out to the left. They are drawn by `PageNav` because the standard `ViewLoop` indicator can't be styled. BACK exits. While charging, START on Batteri opens the **Lading** sub-page (battery %, kW and AC/DC, range, target, time and clock time to target); it polls `/soc` every 60 s only while visible, and BACK returns to Batteri. The proxy caches `/soc` for 45 s while charging (5 min otherwise) and `/soc` also returns `powerKw`, `minutesToTarget`, `chargingType`, `powerStatus`, `currentLimitA`.
- **Climate page:** It shows the title, the status in large text ("Klima startet", "Starter …", "Klima stoppet"), "ca. N min igjen", and a smaller "Utetemperatur 5,9 °C" (outdoor temperature at the car's position, falling back to the watch's last GPS position), plus the last command result. Volvo's v2 APIs can't report whether climatisation is actually running, so "Klima startet" means a start was sent from the watch within the assumed 30-minute run time; it turns to "Klima stoppet" after a stop or when the time runs out. A stop made in the car isn't detected. START opens a menu with "Start klima" and "Stopp klima" whatever the status (the logical choice is preselected): UP/DOWN move, START sends the selected command, BACK cancels. A START press within 0.7 s of the menu opening is ignored, so a double press can't send a command. The watch then polls every 5 s for up to 90 s ("Venter på bilen …"). The command key (`Proxy:CommandKey`) is compiled in by `build.ps1` like the API key.
- **Status page:** "Låst" (green), "Ulåst" (orange) or "Lås: ukjent", then open doors ("Åpen: bagasjelokk", "Alle dører lukket") and windows ("Vindu åpent: soltak", "Alle vinduer lukket") in Norwegian, and when the car last reported. START opens a menu with "Blink" (same 0.7 s guard); the watch then shows "Blinker …" and "Bilen blinket" or the error. Blink is not retried automatically, so one press can't flash the car twice.
- **Info page:** car model, VIN (as returned by Volvo), "Siste kontakt med bilen" (the timestamp in Volvo's energy data, not the time the watch fetched it; the footer shows "Hentet kl. …" for the watch fetch), and the versions that are actually known: watch app, proxy (git SHA of the image) and the Volvo APIs used. Volvo exposes no car software version, so none is shown. START refreshes.
