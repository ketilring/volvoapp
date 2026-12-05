import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

// Full-screen view: big SoC, charging status, cable, range/target, bar with target marker, footer.
class DetailView extends WatchUi.View {
    private var _busy as Boolean = false;
    private var _error as Number? = null;
    private var _attempt as Number = 0;
    private var _timer as Timer.Timer? = null;
    private const MAX_RETRIES = 2;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        refresh();
    }

    function onHide() as Void {
        if (_timer != null) { _timer.stop(); _timer = null; }
        _busy = false;
    }

    // User- or onShow-initiated fetch; resets the retry counter.
    function refresh() as Void {
        if (_busy) { return; }
        _attempt = 0;
        fetch();
    }

    function fetch() as Void {
        _busy = true;
        _error = null;
        WatchUi.requestUpdate();
        new SocRequest(method(:onResult)).start();
    }

    // Retries timeouts/gateway errors a few seconds later: the first request wakes a cold proxy.
    function onResult(result as Dictionary) as Void {
        if (result["ok"] != true && _attempt < MAX_RETRIES && SocRequest.retryable(result["err"])) {
            _attempt++;
            _error = result["err"];
            _timer = new Timer.Timer();
            _timer.start(method(:fetch), 3000, false);
            WatchUi.requestUpdate();
            return;
        }
        _busy = false;
        Store.save(result);
        _error = result["ok"] == true ? null : result["err"];
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        var d = Store.data();
        var soc = d != null ? d["soc"] : null;

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, h * 0.10, Graphics.FONT_TINY, "Volvo XC40", Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        var socText = soc != null ? soc.format("%d") + " %" : "--";
        dc.drawText(cx, h * 0.19, Graphics.FONT_NUMBER_MEDIUM, socText, Graphics.TEXT_JUSTIFY_CENTER);

        var status = d != null ? Txt.charging(d["charging"]) : (_busy ? "Henter ..." : "Ingen data");
        dc.setColor(Txt.isCharging(d) ? Graphics.COLOR_YELLOW : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        var statusY = h * 0.44;
        dc.drawText(cx, statusY, Graphics.FONT_SMALL, status, Graphics.TEXT_JUSTIFY_CENTER);

        // Lines below flow from the status font height, with a small relative gap (~2 px on fenix 7X).
        var smallH = dc.getFontHeight(Graphics.FONT_SMALL);
        var tinyH = dc.getFontHeight(Graphics.FONT_XTINY);
        var y = statusY + smallH + smallH / 12;
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        if (d != null) {
            dc.drawText(cx, y, Graphics.FONT_XTINY, Txt.connected(d["connected"]), Graphics.TEXT_JUSTIFY_CENTER);
            var extra = "";
            if (d["rangeKm"] != null) { extra = d["rangeKm"].format("%d") + " km"; }
            if (d["target"] != null) { extra += (extra.equals("") ? "" : " · ") + "mål " + d["target"].format("%d") + " %"; }
            dc.drawText(cx, y + tinyH, Graphics.FONT_XTINY, extra, Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Bar with target marker.
        var barW = w * 0.64;
        var barX = cx - barW / 2;
        var barY = h * 0.74;
        var barH = 8;
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(barX, barY, barW, barH);
        if (soc != null) {
            dc.setColor(Txt.levelColor(soc), Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(barX, barY, barW * soc / 100, barH);
            if (d["target"] != null) {
                var mx = barX + barW * d["target"] / 100;
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(mx - 1, barY - 4, 3, barH + 8);
            }
        }

        var footer;
        var footColor = Graphics.COLOR_LT_GRAY;
        if (_busy) {
            footer = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")"
                : (d != null ? "Oppdaterer ..." : "");
        } else if (_error != null) {
            footer = Txt.error(_error);
            footColor = Graphics.COLOR_ORANGE;
        } else if (d != null && d["updatedAt"] != null) {
            footer = "Bilen oppdatert " + Txt.when(Txt.parseIso(d["updatedAt"]));
            if (d["stale"] == true) { footer += " (utdatert)"; }
        } else {
            footer = "";
        }
        dc.setColor(footColor, Graphics.COLOR_TRANSPARENT);
        Txt.drawFit(dc, cx, h * 0.80, w * 0.72, footer);

        // Page marker: down arrow to the climate page.
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon([[cx - 7, h * 0.93], [cx + 7, h * 0.93], [cx, h * 0.96]]);
    }
}

class DetailDelegate extends WatchUi.BehaviorDelegate {
    private var _view as DetailView;

    function initialize(view as DetailView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        _view.refresh();
        return true;
    }

    function onNextPage() as Boolean {
        var v = new ClimateView();
        WatchUi.pushView(v, new ClimateDelegate(v), WatchUi.SLIDE_UP);
        return true;
    }
}
