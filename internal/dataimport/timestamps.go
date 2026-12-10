package dataimport

import (
	"fmt"
	"time"
)

const (
	userTimestampLayout = "2006-01-02 15:04:05.999999999Z07:00"
	pageTimestampLayout = "2006-01-02 15:04:05"
)

func parseUserTimestamp(value string) (time.Time, error) {
	parsed, err := time.Parse(userTimestampLayout, value)
	if err != nil {
		return time.Time{}, fmt.Errorf("invalid user timestamp")
	}

	return parsed.UTC().Truncate(time.Microsecond), nil
}

func parsePageTimestamp(value string) (time.Time, error) {
	// Legacy page timestamps have no timezone information.
	// Interpret them as UTC according to our migration policy.
	parsed, err := time.ParseInLocation(
		pageTimestampLayout,
		value,
		time.UTC,
	)
	if err != nil {
		return time.Time{}, fmt.Errorf("invalid page timestamp")
	}

	return parsed.Truncate(time.Microsecond), nil
}
