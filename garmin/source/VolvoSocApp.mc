import Toybox.Application;
import Toybox.Background;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

var gNav as PageNav or Null = null;

(:background)
class VolvoSocApp extends Application.AppBase {
    function initialize() {
        AppBase.initialize();
    }

    function getInitialView() {
        registerBackground();
        $.gNav = new PageNav();
        return $.gNav.initial();
    }

    (:glance)
    function getGlanceView() {
        registerBackground();
        return [new SocGlanceView()];
    }

    function getServiceDelegate() {
        return [new SocServiceDelegate()];
    }

    // Called in the foreground/glance process with the result the background service passed to Background.exit().
    (:glance)
    function onBackgroundData(data) {
        if (data instanceof Dictionary) {
            Store.save(data);
        }
        WatchUi.requestUpdate();
    }

    (:glance)
    function registerBackground() as Void {
        if (Background.getTemporalEventRegisteredTime() == null) {
            Background.registerForTemporalEvent(new Time.Duration(15 * 60));
        }
    }
}

// Pages: Batteri, Klima, Status. UP/DOWN (and swipes) switch pages via onNextPage/onPreviousPage;
// small dots on the left edge show the current page and fade after about a second, like Garmin's own widgets.
// Views are kept so state survives paging.
class PageNav {
    const COUNT = 3;
    const SHOW_MS = 1200;  // includes ~0.2 s slide animation
    private var _page as Number = 0;
    private var _views as Array = [null, null, null];
    private var _delegates as Array = [null, null, null];
    private var _visible as Boolean = false;
    private var _timer as Timer.Timer? = null;

    function initialize() {
    }

    function initial() as Array {
        create(0);
        showDots();
        return [_views[0], _delegates[0]];
    }

    // delta +1 = next (DOWN / swipe up), -1 = previous. No wrap-around.
    function go(delta as Number) as Boolean {
        var p = _page + delta;
        if (p >= 0 && p < COUNT) {
            _page = p;
            create(p);
            WatchUi.switchToView(_views[p], _delegates[p], delta > 0 ? WatchUi.SLIDE_UP : WatchUi.SLIDE_DOWN);
        }
        showDots();
        WatchUi.requestUpdate();
        return true;
    }

    private function create(p as Number) as Void {
        if (_views[p] != null) { return; }
        if (p == 0) {
            var v = new DetailView();
            _views[0] = v; _delegates[0] = new DetailDelegate(v);
        } else if (p == 1) {
            var v = new ClimateView();
            _views[1] = v; _delegates[1] = new ClimateDelegate(v);
        } else {
            var v = new StatusView();
            _views[2] = v; _delegates[2] = new StatusDelegate(v);
        }
    }

    private function showDots() as Void {
        _visible = true;
        if (_timer == null) { _timer = new Timer.Timer(); } else { _timer.stop(); }
        _timer.start(method(:hideDots), SHOW_MS, false);
    }

    function hideDots() as Void {
        _visible = false;
        WatchUi.requestUpdate();
    }

    // Called at the end of each page's onUpdate: dots along the left arc, current page white.
    function draw(dc as Graphics.Dc, page as Number) as Void {
        if (!_visible) { return; }
        var cx = dc.getWidth() / 2.0;
        var cy = dc.getHeight() / 2.0;
        var r = cx - 9;
        var step = Math.toRadians(7);
        for (var i = 0; i < COUNT; i++) {
            var a = (i - (COUNT - 1) / 2.0) * step;
            var x = cx - r * Math.cos(a);
            var y = cy + r * Math.sin(a);
            if (i == page) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(x, y, 4);
            } else {
                dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(x, y, 3);
            }
        }
    }
}