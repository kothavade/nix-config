package executor

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Exercise the real deployment subprocesses without changing the host system.
func TestDarwinActivationCompatibility(t *testing.T) {
	shell, err := exec.LookPath("sh")
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name       string
		userScript string
		systemExit string
		want       string
		wantError  bool
	}{
		{name: "modern generation", want: "system\n"},
		{name: "legacy generation", userScript: "echo user", want: "user\nsystem\n"},
		{name: "user activation failure", userScript: "exit 1", wantError: true},
		{name: "system activation failure", systemExit: "exit 1", want: "system\n", wantError: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			writeScript := func(name, script string) {
				t.Helper()
				if err := os.WriteFile(filepath.Join(dir, name), []byte("#!"+shell+"\n"+script+"\n"), 0755); err != nil {
					t.Fatal(err)
				}
			}
			writeScript("activate", "echo system\n"+tc.systemExit)
			if tc.userScript != "" {
				writeScript("activate-user", tc.userScript)
			}
			var output bytes.Buffer
			stream := &NopWriteCloser{Writer: &output}
			err := switchToConfigurationDarwin("switch", dir, false, stream, stream)
			if (err != nil) != tc.wantError {
				t.Fatalf("error = %v, wantError = %v", err, tc.wantError)
			}
			if output.String() != tc.want {
				t.Fatalf("activation output = %q, want %q", output.String(), tc.want)
			}
		})
	}
}
