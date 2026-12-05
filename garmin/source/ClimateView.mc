import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Position;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Page 2: outdoor temperature (met.no at the watch's last known position) and estimated climatisation state.
// START opens a Start/Stopp menu (START selects, BACK cancels); UP/DOWN only change page. Commands are async, so we poll.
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
        Proxy.request("/climate", Communications.HTTP_REQUEST_METHOD_GET, params, false, method(:onGet));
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
        var menu = new WatchUi.Menu2({:title => "Klima"});
        menu.addItem(new WatchUi.MenuItem("Start klima", null, :start, null));
        menu.addItem(new WatchUi.MenuItem("Stopp klima", null, :stop, null));
        menu.setFocus(isOn() ? 1 : 0);
        WatchUi.pushView(menu, new ClimateMenuDelegate(self), WatchUi.SLIDE_IMMEDIATE);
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
        Proxy.request(_pendingStart ? "/climate/start" : "/climate/stop",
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
        _error = Proxy.commandError(code);
        WatchUi.requestUpdate();
    }

    // ---- helpers -------------------------------------------------------------------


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

        // Centre the title/status/sub/temperature block above the footer.
        var tinyH = dc.getFontHeight(Graphics.FONT_TINY);
        var largeH = dc.getFontHeight(Graphics.FONT_LARGE);
        var xtinyH = dc.getFontHeight(Graphics.FONT_XTINY);
        var blockH = tinyH + tinyH / 4 + largeH + xtinyH * 3;
        var titleY = (h * 0.44 - blockH / 2).toNumber();
        if (titleY < h * 0.10) { titleY = (h * 0.10).toNumber(); }
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, titleY, Graphics.FONT_TINY, "Klima", Graphics.TEXT_JUSTIFY_CENTER);

        var d = data();
        var state = d != null ? d["state"] : null;
        // Volvo's API can't report whether climatisation is running: "on" means a start sent
        // from the watch within the assumed run time; it ends on stop or when the time runs out.
        var status;
        var sub = "";
        var color = Graphics.COLOR_WHITE;
        if (_phase == :sending) {
            status = _pendingStart ? "Starter ..." : "Stopper ...";
            color = Graphics.COLOR_YELLOW;
        } else if ("starting".equals(state) || "stopping".equals(state)) {
            status = "starting".equals(state) ? "Starter ..." : "Stopper ...";
            color = Graphics.COLOR_YELLOW;
        } else if ("on".equals(state)) {
            status = "Klima startet";
            color = Graphics.COLOR_GREEN;
            if (d["minutesLeft"] != null) { sub = "ca. " + d["minutesLeft"].format("%d") + " min igjen"; }
        } else if ("off".equals(state)) {
            status = "Klima stoppet";
        } else {
            status = _phase == :loading ? "Henter ..." : "Ukjent";
        }
        if (_phase == :waiting) {
            sub = "Venter på bilen ...";
        } else if (_phase == :sending) {
            sub = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Sender ...";
        }
        // Status is the key information: largest font that fits the round screen.
        var statusFont = Graphics.FONT_LARGE;
        if (dc.getTextWidthInPixels(status, statusFont) > w * 0.80) { statusFont = Graphics.FONT_MEDIUM; }
        if (dc.getTextWidthInPixels(status, statusFont) > w * 0.80) { statusFont = Graphics.FONT_SMALL; }
        var statusY = titleY + tinyH + tinyH / 4;
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, statusY, statusFont, status, Graphics.TEXT_JUSTIFY_CENTER);

        var subY = statusY + largeH;
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, subY, Graphics.FONT_XTINY, sub, Graphics.TEXT_JUSTIFY_CENTER);

        var t = d != null ? d["outdoorC"] : null;
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, subY + xtinyH * 2, Graphics.FONT_XTINY,
            t != null ? "Utetemperatur " + Txt.temp(t) : "Utetemperatur ukjent", Graphics.TEXT_JUSTIFY_CENTER);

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
            footer = "START: start/stopp klima";
        }
        dc.setColor(footColor, Graphics.COLOR_TRANSPARENT);
        Txt.drawFit(dc, cx, h * 0.80, w * 0.72, footer);
        if ($.gNav != null) { $.gNav.draw(dc, 1); }
    }
}

class ClimateDelegate extends WatchUi.BehaviorDelegate {
    private var _view as ClimateView;

    function initialize(view as ClimateView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    // UP/DOWN only switch pages; commands are only sent from the START menu.
    function onSelect() as Boolean {
        _view.toggle();
        return true;
    }

    function onNextPage() as Boolean { return $.gNav != null ? $.gNav.go(1) : false; }
    function onPreviousPage() as Boolean { return $.gNav != null ? $.gNav.go(-1) : false; }
}

// Native menu: UP/DOWN move, START sends the selected command, BACK cancels.
class ClimateMenuDelegate extends WatchUi.Menu2InputDelegate {
    private const GUARD_MS = 700;   // ignore a double press on START that opened the menu
    private var _view as ClimateView;
    private var _shownAt as Number;

    function initialize(view as ClimateView) {
        Menu2InputDelegate.initialize();
        _view = view;
        _shownAt = System.getTimer();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        if (System.getTimer() - _shownAt < GUARD_MS) { return; }
        // Send before popping: onShow skips its refresh while a command is in flight.
        _view.send(item.getId() == :start);
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
    }
}