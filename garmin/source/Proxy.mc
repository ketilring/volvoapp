import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;

// JSON requests to the proxy. Commands also send X-Command-Key. Calls cb(0, null) if not configured.
module Proxy {
    function request(path as String, verb, params as Dictionary, command as Boolean, cb as Method) as Void {
        var url = Application.Properties.getValue("ProxyUrl");
        var key = Application.Properties.getValue("ApiKey");
        if (url == null || key == null || url.equals("") || key.equals("")) {
            cb.invoke(0, null);
            return;
        }
        var headers = { "X-Api-Key" => key };
        if (command) {
            var ck = Application.Properties.getValue("CommandKey");
            headers["X-Command-Key"] = ck != null ? ck : "";
            headers["Content-Type"] = Communications.REQUEST_CONTENT_TYPE_JSON;
        }
        Communications.makeWebRequest(url + path, params,
            { :method => verb, :headers => headers, :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON },
            cb);
    }

    function commandError(code as Number) as String {
        switch (code) {
            case 403: return "Feil kommando-nøkkel (403)";
            case 429: return "Vent litt før neste kommando";
            case 503: return "Kommandoer er slått av (503)";
        }
        return Txt.error(code);
    }

    // Text for a failed Volvo command result (invokeStatus or proxy mapping).
    function resultError(r) as String {
        if ("REJECTED".equals(r)) { return "Avvist av bilen"; }
        if ("CAR_OFFLINE".equals(r) || "OFFLINE".equals(r)) { return "Bilen er ikke tilkoblet"; }
        if ("TIMEOUT".equals(r)) { return "Bilen svarte ikke"; }
        if ("FORBIDDEN".equals(r)) { return "Ingen tilgang hos Volvo"; }
        if ("ERROR".equals(r)) { return "Feil mot Volvo-API-et"; }
        return "Feil: " + r;
    }
}
