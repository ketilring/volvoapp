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
// paging wraps around. PageNav is the only real view: it draws the current page and, while sliding, two page
// snapshots plus the dots on top (the standard ViewLoop indicator can't be styled, and system view transitions
// would move the dots). Small dots on the left edge stay still ~1.5 s, then slide out to the left.
// Views are kept so state survives paging.
class PageNav extends WatchUi.View {
    const COUNT = 4;
    const TICK_MS = 33;
    const SLIDE_MS = 240;   // page slide (up/down)
    const SHOW_MS = 1500;   // dots stay still for this long after a page change
    const OUT_MS = 260;     // then slide out to the left
    const OUT_PX = 26;

    private var _page as Number = 0;
    private var _views as Array = [null, null, null, null];
    private var _timer as Timer.Timer = new Timer.Timer();
    private var _mode as Symbol = :idle;   // :idle, :slide, :show, :out
    private var _modeAt as Number = 0;
    private var _dir as Number = 1;
    private var _from as BufferedBitmapReference? = null;
    private var _to as BufferedBitmapReference? = null;
    private var _dotDx as Number = 0;

    function initialize() {
        View.initialize();
        _views[0] = new DetailView();
    }

    function initial() as Array {
        return [self, new PageDelegate(self)];
    }

    function onShow() as Void {
        view(_page).onShow();
        if (_mode == :idle) { startDots(); }
    }

    function onHide() as Void {
        view(_page).onHide();
    }

    // START: forwards to the current page (refresh, or open its menu).
    function select() as Boolean {
        if (_mode == :slide) { return true; }
        if (_page == 0) {
            if (Txt.isCharging(Store.data())) {
                var v = new LadingView();
                WatchUi.pushView(v, new LadingDelegate(v), WatchUi.SLIDE_IMMEDIATE);
            } else {
                (view(0) as DetailView).refresh();
            }
        }
        else if (_page == 1) { (view(1) as ClimateView).toggle(); }
        else if (_page == 2) { (view(2) as StatusView).openMenu(); }
        else { (view(3) as InfoView).load(); }
        return true;
    }

    private function view(p as Number) as WatchUi.View {
        if (_views[p] == null) {
            _views[p] = p == 1 ? new ClimateView() : (p == 2 ? new StatusView() : new InfoView());
        }
        return _views[p] as WatchUi.View;
    }

    // delta +1 = next (DOWN / swipe up), -1 = previous. Wraps around like Garmin's own widgets.
    function go(delta as Number) as Boolean {
        if (_mode == :slide) { return true; }
        var next = (_page + delta + COUNT) % COUNT;
        var w = System.getDeviceSettings().screenWidth;
        var h = System.getDeviceSettings().screenHeight;
        // Snapshot both pages so the dots can stay still while the content slides under them.
        _from = Graphics.createBufferedBitmap({:width => w, :height => h});
        view(_page).onUpdate((_from.get() as Graphics.BufferedBitmap).getDc());
        view(_page).onHide();
        _page = next;
        view(_page).onShow();
        _to = Graphics.createBufferedBitmap({:width => w, :height => h});
        view(_page).onUpdate((_to.get() as Graphics.BufferedBitmap).getDc());
        _dir = delta > 0 ? 1 : -1;
        _dotDx = 0;
        setMode(:slide, TICK_MS, true);
        WatchUi.requestUpdate();
        return true;
    }

    private function startDots() as Void {
        _dotDx = 0;
        setMode(:show, SHOW_MS, false);
        WatchUi.requestUpdate();
    }

    private function setMode(mode as Symbol, ms as Number, repeat as Boolean) as Void {
        _mode = mode;
        _modeAt = System.getTimer();
        _timer.stop();
        _timer.start(method(:onTick), ms, repeat);
    }

    function onTick() as Void {
        var t = System.getTimer() - _modeAt;
        if (_mode == :slide) {
            if (t >= SLIDE_MS) {
                _from = null;
                _to = null;
                _timer.stop();
                startDots();
                return;
            }
        } else if (_mode == :show) {
            setMode(:out, TICK_MS, true);
        } else if (_mode == :out) {
            if (t >= OUT_MS) {
                _mode = :idle;
                _timer.stop();
            } else {
                var k = t.toFloat() / OUT_MS;
                _dotDx = -(OUT_PX * k * k).toNumber();   // ease-in: accelerates off the edge
            }
        }
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        if (_mode == :slide && _from != null && _to != null) {
            var h = dc.getHeight();
            var k = (System.getTimer() - _modeAt).toFloat() / SLIDE_MS;
            if (k > 1.0) { k = 1.0; }
            var e = 1.0 - (1.0 - k) * (1.0 - k);   // ease-out
            var off = (h * e).toNumber();
            dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
            dc.clear();
            dc.drawBitmap(0, -_dir * off, _from);
            dc.drawBitmap(0, _dir * (h - off), _to);
        } else {
            view(_page).onUpdate(dc);
        }
        if (_mode != :idle) { drawDots(dc); }
    }

    // Dots on the left arc, current page white. Drawn above the sliding pages so they stand still.
    private function drawDots(dc as Graphics.Dc) as Void {
        var cx = dc.getWidth() / 2.0;
        var cy = dc.getHeight() / 2.0;
        var r = cx - 9;
        var step = Math.toRadians(7);
        for (var i = 0; i < COUNT; i++) {
            var a = (i - (COUNT - 1) / 2.0) * step;
            var x = cx - r * Math.cos(a) + _dotDx;
            var y = cy + r * Math.sin(a);
            if (i == _page) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(x, y, 4);
            } else {
                dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(x, y, 3);
            }
        }
    }
}

class PageDelegate extends WatchUi.BehaviorDelegate {
    private var _nav as PageNav;

    function initialize(nav as PageNav) {
        BehaviorDelegate.initialize();
        _nav = nav;
    }

    function onSelect() as Boolean { return _nav.select(); }
    function onNextPage() as Boolean { return _nav.go(1); }
    function onPreviousPage() as Boolean { return _nav.go(-1); }
}