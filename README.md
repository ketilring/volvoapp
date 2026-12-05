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
