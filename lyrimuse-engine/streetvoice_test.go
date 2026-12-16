package main

import "testing"

func TestStreetVoiceCNBuiltin(t *testing.T) {
	const bundle = "streetvoice.streetvoice.streetvoicecn"
	f := loadFeatureFlagsFromJSON(t, `{"players":["streetvoice_cn"],"trusted_players":{"streetvoice.streetvoice.streetvoicecn":"街声"}}`)
	if len(f.Players) != 1 || !f.Players[playerStreetVoiceCN] {
		t.Fatalf("StreetVoice selection: %v", f.Players)
	}
	if !isKnownPlayerBundleID(bundle) || playerForBundleID(bundle) != playerStreetVoiceCN {
		t.Fatal("StreetVoice CN bundle not recognized")
	}
	if playerProcessNameFor(playerStreetVoiceCN) != "streetvoice" || mediaPlayerLabel(bundle) != "StreetVoice (macOS)" {
		t.Fatal("StreetVoice CN process or scrobble label mismatch")
	}
	if playerNativeLyricSource(playerStreetVoiceCN) != "" {
		t.Fatal("StreetVoice has no native lyrics provider")
	}
}
