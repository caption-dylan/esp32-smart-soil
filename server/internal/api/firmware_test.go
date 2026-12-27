package api

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

func TestAuthenticatedFirmwareManifestAndDownload(t *testing.T) {
	a := fixtureAt(t, "https://example.test/soil/", "/soil")
	root := t.TempDir()
	t.Setenv("SMART_HOME_FIRMWARE_DIR", root)

	image := []byte("test-firmware-image")
	version := "2.4.0"
	versionDir := filepath.Join(root, version)
	if err := os.MkdirAll(versionDir, 0700); err != nil {
		t.Fatal(err)
	}
	imagePath := filepath.Join(versionDir, "smart-soil.bin")
	if err := os.WriteFile(imagePath, image, 0600); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(image)
	manifest := map[string]any{
		"version": version,
		"size": len(image),
		"sha256": hex.EncodeToString(sum[:]),
	}
	data, err := json.Marshal(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(root, "manifest.json"), data, 0600); err != nil {
		t.Fatal(err)
	}

	token := secret()
	deviceID := "soil-ota-01"
	home := model.Home{ID: "ota-home", OwnerID: "ota-owner", Name: "OTA"}
	device := model.Device{ID: deviceID, HomeID: home.ID, Type: "SMART_IRRIGATION", FirmwareVersion: "2.3.0"}
	credential := model.DeviceCredential{DeviceID: deviceID, TokenHash: digest(token)}
	if err = db.Put(a.s.store.DB, "homes", home.ID, home.OwnerID, home); err != nil {
		t.Fatal(err)
	}
	if err = db.Put(a.s.store.DB, "devices", device.ID, device.HomeID, device); err != nil {
		t.Fatal(err)
	}
	if err = db.Put(a.s.store.DB, "device_credentials", device.ID, device.ID, credential); err != nil {
		t.Fatal(err)
	}

	request := func(path, bearerToken, headerDevice string) *http.Response {
		t.Helper()
		req, e := http.NewRequest(http.MethodGet, a.url+path, nil)
		if e != nil {
			t.Fatal(e)
		}
		if bearerToken != "" {
			req.Header.Set("Authorization", "Bearer "+bearerToken)
		}
		if headerDevice != "" {
			req.Header.Set("X-Device-ID", headerDevice)
		}
		res, e := http.DefaultClient.Do(req)
		if e != nil {
			t.Fatal(e)
		}
		return res
	}

	manifestPath := prefix + "/devices/" + deviceID + "/firmware/manifest"
	for _, tc := range []struct {
		name, token, id string
		want int
	}{
		{"missing token", "", deviceID, http.StatusUnauthorized},
		{"wrong token", secret(), deviceID, http.StatusUnauthorized},
		{"wrong device identity", token, "another-device", http.StatusUnauthorized},
	} {
		t.Run(tc.name, func(t *testing.T) {
			res := request(manifestPath, tc.token, tc.id)
			res.Body.Close()
			if res.StatusCode != tc.want {
				t.Fatalf("got HTTP %d, want %d", res.StatusCode, tc.want)
			}
		})
	}

	res := request(manifestPath, token, deviceID)
	if res.StatusCode != http.StatusOK {
		res.Body.Close()
		t.Fatalf("manifest HTTP status: %d", res.StatusCode)
	}
	var got struct {
		Version string `json:"version"`
		Size int64 `json:"size"`
		SHA256 string `json:"sha256"`
		URL string `json:"url"`
	}
	if err = json.NewDecoder(res.Body).Decode(&got); err != nil {
		res.Body.Close()
		t.Fatal(err)
	}
	res.Body.Close()
	if got.Version != version || got.Size != int64(len(image)) || got.SHA256 != hex.EncodeToString(sum[:]) {
		t.Fatalf("unexpected manifest: %+v", got)
	}
	if !strings.HasPrefix(got.URL, "https://example.test/soil"+manifestPath[:strings.LastIndex(manifestPath, "/manifest")]) ||
		!strings.Contains(got.URL, "version="+version) {
		t.Fatalf("unexpected authenticated download URL: %s", got.URL)
	}

	downloadPath := prefix + "/devices/" + deviceID + "/firmware/download?version=" + version
	res = request(downloadPath, token, deviceID)
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		t.Fatalf("download HTTP status: %d", res.StatusCode)
	}
	downloaded, err := os.ReadFile(imagePath)
	if err != nil {
		t.Fatal(err)
	}
	if res.ContentLength != int64(len(downloaded)) {
		t.Fatalf("download Content-Length %d, want %d", res.ContentLength, len(downloaded))
	}
	_ = time.Second
}
