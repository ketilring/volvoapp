import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

// Sub-page of Batteri, pushed with START while charging. Polls /soc once a minute while visible
// (the proxy caches charging data for 45 s, and Volvo's data only moves every few minutes).
class LadingView extends WatchUi.View {
    private const REFRESH_MS = 60000;
    private const MAX_RETRIES = 2;

    private var _busy as Boolean = false;
    private var _error as Number? = null;
    private var _attempt as Number = 0;
    private var _tick as Timer.Timer? = null;
    private var _retry as Timer.Timer? = null;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        var f = Store.fetched();
        if (f == null || Time.now().value() - f > 30) { refresh(); }
        _tick = new Timer.Timer();
        _tick.start(method(:refresh), REFRESH_MS, true);
    }

    function onHide() as Void {
        if (_tick != null) { _tick.stop(); _tick = null; }
        if (_retry != null) { _retry.stop(); _retry = null; }
        _busy = false;
    }

    function refresh() as Void {
        if (_busy) { return; }
        _attempt = 0;
        fetch();
    }

    function fetch() as Void {
        _busy = true;
        WatchUi.requestUpdate();
        new SocRequest(method(:onResult)).start();
    }

    function onResult(result as Dictionary) as Void {
        if (result["ok"] != true && _attempt < MAX_RETRIES && SocRequest.retryable(result["err"])) {
            _attempt++;
            _retry = new Timer.Timer();
            _retry.start(method(:fetch), 3000, false);
            WatchUi.requestUpdate();
            return;
        }
        _busy = false;
        Store.save(result);
        _error = result["ok"] == true ? null : result["err"];
        WatchUi.requestUpdate();
    }

    // 11.0 -> "11,0"
    private function dec(v) as String {
        var s = v.toFloat().format("%.1f");
        var dot = s.find(".");
        return dot != null ? s.substring(0, dot) + "," + s.substring(dot + 1, s.length()) : s;
    }

    private function dur(min as Number) as String {
        if (min < 60) { return min + " min"; }
        return (min / 60) + " t " + (min % 60) + " min";
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        Txt.drawHeader(dc, "Lading");

        var d = Store.data();
        var charging = Txt.isCharging(d);
        var soc = d != null ? d["soc"] : null;

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * Txt.SOC_Y, Graphics.FONT_NUMBER_MEDIUM, soc != null ? soc.format("%d") + " %" : "--", Graphics.TEXT_JUSTIFY_CENTER);

        var barY = h * 0.425;
        Txt.drawBar(dc, barY, soc, d != null ? d["target"] : null, true);

        var tinyH = dc.getFontHeight(Graphics.FONT_XTINY);
        var y = barY + 10 + tinyH;
        var l1;
        var l2 = "";
        var l3 = "";
        if (d == null) {
            l1 = _busy ? "Henter ..." : "Ingen data";
        } else if (charging) {
            l1 = "";
            if (d["chargingType"] != null) { l1 = d["chargingType"].toString(); }
            if (d["powerKw"] != null) { l1 += (l1.equals("") ? "" : " · ") + dec(d["powerKw"]) + " kW"; }
            if (d["currentLimitA"] != null) { l1 += (l1.equals("") ? "" : " · ") + d["currentLimitA"].format("%d") + " A"; }
            if (l1.equals("")) { l1 = "Lader"; }
            var m = d["minutesToTarget"];
            var t0 = Txt.parseIso(d["updatedAt"]);
            if (m != null && t0 != null) {
                var end = t0 + m * 60;
                var left = (end - Time.now().value()) / 60;
                if (left < 0) { left = 0; }
                l2 = "Ferdig " + Txt.when(end) + " · " + dur(left);
            }
        } else {
            l1 = Txt.charging(d["charging"]);
            l2 = Txt.connected(d["connected"]);
        }
        if (d != null && d["rangeKm"] != null) { l3 = "Rekkevidde " + d["rangeKm"].format("%d") + " km"; }
        dc.setColor(charging ? Graphics.COLOR_YELLOW : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, y, Graphics.FONT_XTINY, l1, Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        var step = tinyH - 3;
        var row = 1;
        if (d != null && d["powerStatus"] != null) {
            dc.drawText(cx, y + row * step, Graphics.FONT_XTINY, d["powerStatus"].toString(), Graphics.TEXT_JUSTIFY_CENTER);
            row++;
        }
        dc.drawText(cx, y + row * step, Graphics.FONT_XTINY, l2, Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, y + (row + 1) * step, Graphics.FONT_XTINY, l3, Graphics.TEXT_JUSTIFY_CENTER);
        var footer = "";
        var footColor = Graphics.COLOR_LT_GRAY;
        if (_busy) {
            footer = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Oppdaterer ...";
        } else if (_error != null) {
            footer = Txt.error(_error);
            footColor = Graphics.COLOR_ORANGE;
        } else if (d != null && d["updatedAt"] != null) {
            footer = "Bilen oppdatert " + Txt.when(Txt.parseIso(d["updatedAt"]));
            if (d["stale"] == true) { footer += " (utdatert)"; }
        }
        Txt.drawFooter(dc, footColor, footer);
    }
}

class LadingDelegate extends WatchUi.BehaviorDelegate {
    private var _view as LadingView;

    function initialize(view as LadingView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        _view.refresh();
        return true;
    }

    function onBack() as Boolean {
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
        return true;
    }
}
