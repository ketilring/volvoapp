import Toybox.Application;
import Toybox.Background;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;

// Fetches GET {ProxyUrl}/soc with the X-Api-Key header and hands a result dictionary to the callback:
// {"ok"=>true, "d"=>json, "t"=>epoch} or {"ok"=>false, "err"=>code, "t"=>epoch}.
(:background)
class SocRequest {
    private var _callback as Method;

    function initialize(callback as Method) {
        _callback = callback;
    }

    // Codes worth retrying: the first request after scale-to-zero wakes the proxy but may time out.
    // -2/-3 are Bluetooth timeouts (phone didn't answer in time), -300 the phone's HTTP timeout.
    static function retryable(code) as Boolean {
        return code == -2 || code == -3 || code == -300 || code == -1004
            || code == 502 || code == 503 || code == 504;
    }

    function start() as Void {
        var url = Application.Properties.getValue("ProxyUrl");
        var key = Application.Properties.getValue("ApiKey");
        if (url == null || key == null || url.equals("") || key.equals("")) {
            _callback.invoke({ "ok" => false, "err" => 0, "t" => Time.now().value() });
            return;
        }
        Communications.makeWebRequest(
            url + "/soc",
            null,
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => { "X-Api-Key" => key },
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onReceive));
    }

    function onReceive(code as Number, data as Dictionary or String or Null) as Void {
        var now = Time.now().value();
        if (code == 200 && data instanceof Dictionary) {
            _callback.invoke({ "ok" => true, "d" => data, "t" => now });
        } else {
            _callback.invoke({ "ok" => false, "err" => code, "t" => now });
        }
    }
}

(:background)
class SocServiceDelegate extends System.ServiceDelegate {
    function initialize() {
        ServiceDelegate.initialize();
    }

    private var _retried as Boolean = false;

    function onTemporalEvent() as Void {
        new SocRequest(method(:onResult)).start();
    }

    // One immediate retry: the failed request has usually woken the proxy by now.
    // If the 30 s background budget runs out first, the next temporal event tries again.
    function onResult(result as Dictionary) as Void {
        if (result["ok"] != true && !_retried && SocRequest.retryable(result["err"])) {
            _retried = true;
            new SocRequest(method(:onResult)).start();
            return;
        }
        Background.exit(result);
    }
}
