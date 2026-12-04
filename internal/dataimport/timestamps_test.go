package dataimport

import (
	"testing"
	"time"
)

func TestParseUserTimestamp(t *testing.T) {
	tests := []struct {
		name  string
		input string
		want  string
	}{
		{
			name:  "UTC",
			input: "2026-11-07 10:47:48.123456+00:00",
			want:  "2026-11-07T10:47:48.123456Z",
		},
		{
			name:  "positive offset",
			input: "2026-11-07 11:47:48.826436688+01:00",
			want:  "2026-11-07T10:47:48.826436Z",
		},
		{
			name:  "negative offset",
			input: "2026-11-07 05:47:48.123456789-05:00",
			want:  "2026-11-07T10:47:48.123456Z",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := parseUserTimestamp(tt.input)
			if err != nil {
				t.Fatal(err)
			}

			if got.Format(time.RFC3339Nano) != tt.want {
				t.Fatalf("got %v, want %s", got, tt.want)
			}
		})
	}
}

func TestParseUserTimestampRejectsInvalidValues(t *testing.T) {
	for _, value := range []string{
		"",
		"invalid",
		"2026-11-07 10:47:48",
		"2026-02-30 10:47:48+00:00",
	} {
		if _, err := parseUserTimestamp(value); err == nil {
			t.Errorf("expected rejection of %q", value)
		}
	}
}

func TestParsePageTimestamp(t *testing.T) {
	value := "2026-11-07 12:30:00"

	got, err := parsePageTimestamp(value)
	if err != nil {
		t.Fatal(err)
	}

	if got.Format(time.RFC3339) != "2026-11-07T12:30:00Z" {
		t.Fatalf("unexpected timestamp: %v", got)
	}

	if got.Location() != time.UTC {
		t.Fatal("expected UTC location")
	}
}

func TestParsePageTimestampRejectsInvalidValues(t *testing.T) {
	for _, value := range []string{
		"",
		"invalid",
		"2026-11-07 12:30:00+01:00",
	} {
		if _, err := parsePageTimestamp(value); err == nil {
			t.Errorf("expected rejection of %q", value)
		}
	}
}
