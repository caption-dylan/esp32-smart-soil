package api

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"github.com/caption-dylan/esp32-smart-soil/server/internal/model"
	db "github.com/caption-dylan/esp32-smart-soil/server/internal/repository/sqlite"
)

const maxOTAFirmwareSize = 0xF0000

var otaVersionPattern = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)

type otaManifest struct {
	Version string `json:"version"`
	Size int64 `json:"size"`
	SHA256 string `json:"sha256"`
	URL string `json:"url,omitempty"`
}

func firmwareDirectory() string {
	if value := strings.TrimSpace(os.Getenv("SMART_HOME_FIRMWARE_DIR")); value != "" {
		return filepath.Clean(value)
	}
	return filepath.Join("/var/lib/smart-home", "firmware")
}

func (s *Server) firmwareRoutes() {
	s.mux.HandleFunc("GET "+prefix+"/devices/{id}/firmware/manifest", s.firmwareManifest)
	s.mux.HandleFunc("GET "+prefix+"/devices/{id}/firmware/download", s.firmwareDownload)
}

// firmwareDevice authenticates the same device bearer token used by the WSS
// connection and binds it to the exact registered device ID in the request.
func (s *Server) firmwareDevice(w http.ResponseWriter, r *http.Request) (model.Device, bool) {
	id := r.PathValue("id")
	if !validID(id) || r.Header.Get("X-Device-ID") != id {
		respond(w, 401, "UNAUTHORIZED", "Invalid device credentials", nil)
		return model.Device{}, false
	}
	token := ""
	func() {
		defer func() {
			if recover() != nil {
				token = ""
			}
		}()
		token = bearer(r)
	}()
	if token == "" || !s.authorizeDevice(r, id, digest(token)) {
		respond(w, 401, "UNAUTHORIZED", "Invalid device credentials", nil)
		return model.Device{}, false
	}
	device, err := db.Get[model.Device](s.store.DB, "devices", id)
	if err != nil || !device.IsSoil() {
		respond(w, 404, "NOT_FOUND", "Firmware resource not found", nil)
		return model.Device{}, false
	}
	return device, true
}

func (s *Server) readOTAManifest() (otaManifest, string, error) {
	root := firmwareDirectory()
	manifestPath := filepath.Join(root, "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		return otaManifest{}, "", err
	}
	var manifest otaManifest
	if err = json.Unmarshal(data, &manifest); err != nil {
		return otaManifest{}, "", err
	}
	if !otaVersionPattern.MatchString(manifest.Version) || manifest.Size <= 0 ||
		manifest.Size > maxOTAFirmwareSize || len(manifest.SHA256) != 64 {
		return otaManifest{}, "", fmt.Errorf("invalid firmware manifest")
	}
	if _, err = hex.DecodeString(manifest.SHA256); err != nil {
		return otaManifest{}, "", fmt.Errorf("invalid firmware digest")
	}
	firmwarePath := filepath.Join(root, manifest.Version, "smart-soil.bin")
	info, err := os.Stat(firmwarePath)
	if err != nil || !info.Mode().IsRegular() || info.Size() != manifest.Size {
		return otaManifest{}, "", fmt.Errorf("firmware image missing or size mismatch")
	}
	file, err := os.Open(firmwarePath)
	if err != nil {
		return otaManifest{}, "", err
	}
	hash := sha256.New()
	_, copyErr := io.Copy(hash, file)
	closeErr := file.Close()
	if copyErr != nil {
		return otaManifest{}, "", copyErr
	}
	if closeErr != nil {
		return otaManifest{}, "", closeErr
	}
	if hex.EncodeToString(hash.Sum(nil)) != strings.ToLower(manifest.SHA256) {
		return otaManifest{}, "", fmt.Errorf("firmware digest mismatch")
	}
	return manifest, firmwarePath, nil
}

func (s *Server) firmwareManifest(w http.ResponseWriter, r *http.Request) {
	defer recoverHTTP(w)
	if _, ok := s.firmwareDevice(w, r); !ok {
		return
	}
	manifest, _, err := s.readOTAManifest()
	if err != nil {
		respond(w, 503, "FIRMWARE_UNAVAILABLE", "Firmware update is not available", nil)
		return
	}
	if s.publicURL == "" {
		respond(w, 503, "FIRMWARE_UNAVAILABLE", "Public HTTPS URL is not configured", nil)
		return
	}
	manifest.URL = strings.TrimRight(s.publicURL, "/") + prefix +
		"/devices/" + r.PathValue("id") + "/firmware/download?version=" + manifest.Version
	body, err := json.Marshal(manifest)
	if err != nil {
		respond(w, 500, "STORAGE_ERROR", "Unable to encode firmware manifest", nil)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	_, _ = w.Write(body)
}

func (s *Server) firmwareDownload(w http.ResponseWriter, r *http.Request) {
	defer recoverHTTP(w)
	if _, ok := s.firmwareDevice(w, r); !ok {
		return
	}
	manifest, firmwarePath, err := s.readOTAManifest()
	if err != nil {
		respond(w, 503, "FIRMWARE_UNAVAILABLE", "Firmware update is not available", nil)
		return
	}
	if r.URL.Query().Get("version") != manifest.Version {
		respond(w, 404, "NOT_FOUND", "Firmware version not found", nil)
		return
	}
	file, err := os.Open(firmwarePath)
	if err != nil {
		respond(w, 503, "FIRMWARE_UNAVAILABLE", "Firmware image is unavailable", nil)
		return
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || info.Size() != manifest.Size {
		respond(w, 503, "FIRMWARE_UNAVAILABLE", "Firmware image is unavailable", nil)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	http.ServeContent(w, r, "smart-soil.bin", info.ModTime(), file)
}
