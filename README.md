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
```
Login is manual: the app opens the authorize URL, you log in, the browser lands on the redirect URL (the page may 404), and you paste the full URL from the address bar (or just the code) into the console. The `state` value is validated. If the redirect URI is a plain `http://localhost` or `http://127.0.0.1` address, the app instead listens on it automatically.

Tokens are stored in `%LOCALAPPDATA%\VolvoApp\tokens.json` and refreshed automatically.

Volvo ID has migrated to a new IAM (Keycloak). New clients (`vid-…`) authenticate at `https://auth.volvocars.com/realms/volvocars/protocol/openid-connect/auth` and `/token`; legacy `dc-…` clients still use `https://volvoid.eu.volvocars.com/as/...`. The app picks the endpoint from the client id prefix and uses PKCE (S256) plus client_secret_basic.

Scopes default to `openid energy:state:read`; override with `Volvo:Scopes` (space-separated), e.g. add `conve:vehicle_relation` if it's enabled for your client. Without that scope the vehicle list call fails, so set `Volvo:Vin`. `login` prints the authorize request (client id masked) and troubleshooting hints; `check` requests the authorize URL once (no redirect) and reports whether Volvo rejects it (e.g. `error=invalid_scope`).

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
- In hosting, set the same values as environment variables (`Volvo__ClientId`, `Volvo__ClientSecret`, `Volvo__VccApiKey`, `Volvo__Vin`, `Volvo__TokenPath`, `Proxy__ApiKey`).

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
```
- First run opens **Settings**: proxy URL (e.g. `https://volvosoc-proxy.<id>.northeurope.azurecontainerapps.io`) and the `Proxy:ApiKey`. They are saved in `%APPDATA%\VolvoApp\tray.json`, with the key encrypted using Windows DPAPI for the current user.
- The icon shows the SoC number, with the background colour following the level (red < 20, yellow < 50, green) and a yellow dot while charging. The tooltip shows SoC, range and charging status.
- Left-click opens a popup with SoC, charging status, cable state, range, target, and the time the car last updated. It refreshes if the data is older than 5 minutes.
- Right-click menu (Norwegian UI): Oppdater, Innstillinger …, Start med Windows (writes `HKCU\...\Run`), Avslutt. All user-facing text and date/number formats are Norwegian (nb-NO).
- It refreshes every 15 minutes (configurable, minimum 5) and pauses while the PC is locked or asleep. The first call after the proxy has scaled to zero can take 20–40 s, so the HTTP timeout is 90 s.
