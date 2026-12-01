pragma Singleton
import QtQuick

QtObject {
    property var values: ({})
    property string productId: "omegamorph"
    property string defaultModel: "lucy-2.6"
    property bool rtcEnabled: true
    property var capabilities: ({ rtc: true, recording: true })

    function hasCapability(name) {
        return capabilities[name] === true
    }

    function capabilityUnavailableReason(name) {
        return hasCapability(name) ? "" : "The requested capability is unavailable in this build"
    }

    function value(key, defaultValue) {
        const stored = values[key]
        return stored !== undefined && stored !== null ? stored : defaultValue
    }
    function setValue(key, newValue) {
        const next = values
        next[key] = newValue
        values = next
        return true
    }
}
