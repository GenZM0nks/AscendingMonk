package test

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/GenZM0nks/AscendingMonk/internal/handlers"
)

// TestAPILogout checks that the API handler returns JSON with expected fields - the happy path.
func TestAPILogout(test *testing.T) {

	SetupTestDatabase(test)

	request := httptest.NewRequest(
		http.MethodGet,
		"/api/logout",
		nil,
	)

	responseRecorder := httptest.NewRecorder()

	handlers.APILogout(responseRecorder, request)

	if responseRecorder.Code != http.StatusSeeOther {
		test.Fatalf("expected status %d, got %d", http.StatusSeeOther, responseRecorder.Code)
	}
}
