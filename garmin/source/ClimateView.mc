import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Position;
import Toybox.Timer;
import Toybox.WatchUi;

// Page 2: outdoor temperature (met.no at the watch's last known position) and estimated climatisation state.
// START toggles: start asks for confirmation, stop is sent directly. Commands are async on the proxy, so we poll.
class ClimateView extends WatchUi.View {
    private const POLL_MS = 5000;
    private const MAX_POLLS = 18;      // ~90 s for the car round-trip
    private const MAX_RETRIES = 2;     // a cold proxy may time out the first request

    private var _phase as Symbol = :idle;   // :idle, :loading, :sending, :waiting
    private var _error as String? = null;
    private var _attempt as Number = 0;
    private var _polls as Number = 0;
    private var _pendingStart as Boolean = false;
    private var _timer as Timer.Timer? = null;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        if (_phase == :idle) { load(); }
    }

    function onHide() as Void {
        stopTimer();
        _phase = :idle;
    }

    // ---- data -------------------------------------------------------------------------

    function data() as Dictionary? {
        var d = Application.Storage.getValue("climate");
        return d instanceof Dictionary ? d : null;
    }

    function isOn() as Boolean {
        var d = data();
        return d != null && "on".equals(d["state"]);
    }

    function busy() as Boolean {
        return _phase != :idle;
    }

    function load() as Void {
        _phase = :loading;
        _attempt = 0;
        _error = null;
        get();
    }

    function get() as Void {
        WatchUi.requestUpdate();
        var params = {} as Dictionary;
        var pos = lastPosition();
        if (pos != null) {
            params["lat"] = pos[0].format("%.2f");
            params["lon"] = pos[1].format("%.2f");
        }
        request("/climate", Communications.HTTP_REQUEST_METHOD_GET, params, false, method(:onGet));
    }

    // Last known GPS fix (rounded to ~1 km); null if the watch has never had one.
    private function lastPosition() as Array? {
        var info = Position.getInfo();
        if (info == null || info.position == null || info.accuracy == Position.QUALITY_NOT_AVAILABLE) { return null; }
        var deg = info.position.toDegrees();
        if (deg[0] == 0.0 && deg[1] == 0.0) { return null; }
        return deg;
    }

    function onGet(code as Number, body as Dictionary or String or Null) as Void {
        if (code == 200 && body instanceof Dictionary) {
            save(body);
            if (_phase == :waiting && isPending(body)) {
                if (_polls < MAX_POLLS) { _polls++; schedule(method(:get), POLL_MS); return; }
                _error = "Bilen har ikke svart ennå";
            } else if (_phase == :waiting) {
                _error = resultText(body);
            }
            _phase = :idle;
        } else if (retry(code, method(:get))) {
            return;
        } else if (_phase == :waiting && _polls < MAX_POLLS) {
            _polls++;
            schedule(method(:get), POLL_MS);
            return;
        } else {
            _phase = :idle;
            _error = Txt.error(code);
        }
        WatchUi.requestUpdate();
    }

    // ---- commands ------------------------------------------------------------------

    function toggle() as Void {
        if (busy()) { return; }
        if (isOn()) {
            send(false);
        } else {
            var c = new ClimateConfirmView();
            WatchUi.pushView(c, new ClimateConfirmDelegate(self, c), WatchUi.SLIDE_IMMEDIATE);
        }
    }

    function send(start as Boolean) as Void {
        _pendingStart = start;
        _phase = :sending;
        _attempt = 0;
        _error = null;
        post();
    }

    function post() as Void {
        WatchUi.requestUpdate();
        request(_pendingStart ? "/climate/start" : "/climate/stop",
            Communications.HTTP_REQUEST_METHOD_POST, {}, true, method(:onPost));
    }

    function onPost(code as Number, body as Dictionary or String or Null) as Void {
        // 409 = a command is already running (e.g. our own retried request got through): just follow it.
        if (code == 202 || code == 200 || code == 409) {
            if (body instanceof Dictionary) { save(body); }
            _phase = :waiting;
            _polls = 0;
            schedule(method(:get), POLL_MS);
            return;
        }
        if (retry(code, method(:post))) { return; }
        _phase = :idle;
        _error = commandError(code);
        WatchUi.requestUpdate();
    }

    // ---- helpers -------------------------------------------------------------------

    private function request(path as String, verb, params as Dictionary, command as Boolean, cb as Method) as Void {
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

    private function retry(code as Number, m as Method) as Boolean {
        if (_attempt < MAX_RETRIES && SocRequest.retryable(code)) {
            _attempt++;
            schedule(m, 3000);
            WatchUi.requestUpdate();
            return true;
        }
        return false;
    }

    private function schedule(m as Method, ms as Number) as Void {
        stopTimer();
        _timer = new Timer.Timer();
        _timer.start(m, ms, false);
    }

    private function stopTimer() as Void {
        if (_timer != null) { _timer.stop(); _timer = null; }
    }

    private function save(body as Dictionary) as Void {
        // POST responses carry no temperature; keep the last known one.
        var old = data();
        if (body["outdoorC"] == null && old != null && old["outdoorC"] != null) { body["outdoorC"] = old["outdoorC"]; }
        Application.Storage.setValue("climate", body);
    }

    private function isPending(d as Dictionary) as Boolean {
        return "starting".equals(d["state"]) || "stopping".equals(d["state"]);
    }

    private function commandError(code as Number) as String {
        switch (code) {
            case 403: return "Feil kommando-nøkkel (403)";
            case 429: return "Vent litt før neste kommando";
            case 503: return "Kommandoer er slått av (503)";
        }
        return Txt.error(code);
    }

    // Text for the result of the last command; null when it simply succeeded.
    function resultText(d as Dictionary) as String? {
        var r = d["lastResult"];
        if (r == null || "COMPLETED".equals(r)) { return null; }
        var what = "start".equals(d["lastCommand"]) ? "Start" : "Stopp";
        if ("REJECTED".equals(r)) { return what + " avvist av bilen"; }
        if ("CAR_OFFLINE".equals(r) || "OFFLINE".equals(r)) { return "Bilen er ikke tilkoblet"; }
        if ("TIMEOUT".equals(r)) { return "Bilen svarte ikke"; }
        if ("FORBIDDEN".equals(r)) { return "Ingen tilgang hos Volvo"; }
        if ("ERROR".equals(r)) { return "Feil mot Volvo-API-et"; }
        return what + ": " + r;
    }

    // ---- drawing -------------------------------------------------------------------

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        // Page marker: up arrow back to the battery page.
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([[cx - 7, h * 0.07], [cx + 7, h * 0.07], [cx, h * 0.04]]);

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.10, Graphics.FONT_TINY, "Klima", Graphics.TEXT_JUSTIFY_CENTER);

        var d = data();
        var t = d != null ? d["outdoorC"] : null;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.21, Graphics.FONT_LARGE, t != null ? Txt.temp(t) : "--", Graphics.TEXT_JUSTIFY_CENTER);
        var largeH = dc.getFontHeight(Graphics.FONT_LARGE);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.21 + largeH, Graphics.FONT_XTINY, t != null ? "ute nå (yr)" : "ute: ukjent posisjon", Graphics.TEXT_JUSTIFY_CENTER);

        var state = d != null ? d["state"] : null;
        var status;
        var color = Graphics.COLOR_WHITE;
        if (_phase == :sending) {
            status = _pendingStart ? "Starter ..." : "Stopper ...";
            color = Graphics.COLOR_YELLOW;
        } else if ("starting".equals(state) || "stopping".equals(state)) {
            status = "starting".equals(state) ? "Starter ..." : "Stopper ...";
            color = Graphics.COLOR_YELLOW;
        } else if ("on".equals(state)) {
            status = "Klima på";
            color = Graphics.COLOR_GREEN;
        } else if ("off".equals(state)) {
            status = "Klima av";
        } else {
            status = _phase == :loading ? "Henter ..." : "Ukjent";
        }
        var statusY = h * 0.50;
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, statusY, Graphics.FONT_SMALL, status, Graphics.TEXT_JUSTIFY_CENTER);

        var smallH = dc.getFontHeight(Graphics.FONT_SMALL);
        var sub = "";
        if ("on".equals(state) && d["minutesLeft"] != null) {
            sub = "ca. " + d["minutesLeft"].format("%d") + " min igjen";
        } else if (_phase == :waiting) {
            sub = "Venter på bilen ...";
        } else if (_phase == :sending) {
            sub = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Sender ...";
        }
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, statusY + smallH + smallH / 12, Graphics.FONT_XTINY, sub, Graphics.TEXT_JUSTIFY_CENTER);

        var footer;
        var footColor = Graphics.COLOR_LT_GRAY;
        if (_error != null) {
            footer = _error;
            footColor = Graphics.COLOR_ORANGE;
        } else if (_phase == :loading) {
            footer = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Oppdaterer ...";
        } else if (busy()) {
            footer = "";
        } else if (d != null && resultText(d) != null) {
            footer = resultText(d);
            footColor = Graphics.COLOR_ORANGE;
        } else {
            footer = "on".equals(state) ? "START: stopp klima" : "START: start klima";
        }
        dc.setColor(footColor, Graphics.COLOR_TRANSPARENT);
        Txt.drawFit(dc, cx, h * 0.80, w * 0.72, footer);
    }
}

class ClimateDelegate extends WatchUi.BehaviorDelegate {
    private var _view as ClimateView;

    function initialize(view as ClimateView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        _view.toggle();
        return true;
    }

    function onPreviousPage() as Boolean {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
        return true;
    }

    function onNextPage() as Boolean {
        _view.load();
        return true;
    }
}

class ClimateConfirmDelegate extends WatchUi.BehaviorDelegate {
    private var _view as ClimateView;
    private var _confirm as ClimateConfirmView;

    function initialize(view as ClimateView, confirm as ClimateConfirmView) {
        BehaviorDelegate.initialize();
        _view = view;
        _confirm = confirm;
    }

    function onNextPage() as Boolean { _confirm.toggleChoice(); return true; }
    function onPreviousPage() as Boolean { _confirm.toggleChoice(); return true; }

    function onSelect() as Boolean {
        var yes = _confirm.yes;
        // Send before popping: onShow skips its refresh while a command is in flight.
        if (yes) { _view.send(true); }
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
        return true;
    }

    function onBack() as Boolean {
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
        return true;
    }
}

// Norwegian yes/no prompt with "Nei" preselected, so a double press on START never starts the car.
class ClimateConfirmView extends WatchUi.View {
    var yes as Boolean = false;

    function initialize() {
        View.initialize();
    }

    function toggleChoice() as Void {
        yes = !yes;
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.24, Graphics.FONT_MEDIUM, "Starte klima?", Graphics.TEXT_JUSTIFY_CENTER);
        option(dc, cx, h * 0.44, w * 0.5, "Nei", !yes);
        option(dc, cx, h * 0.60, w * 0.5, "Ja", yes);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.80, Graphics.FONT_XTINY, "OPP/NED: velg · START: ok", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function option(dc as Graphics.Dc, cx, y, bw, text as String, selected as Boolean) as Void {
        var fh = dc.getFontHeight(Graphics.FONT_SMALL);
        if (selected) {
            dc.setColor(Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(cx - bw / 2, y - 2, bw, fh + 4, 8);
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, y, Graphics.FONT_SMALL, text, Graphics.TEXT_JUSTIFY_CENTER);
    }
}
