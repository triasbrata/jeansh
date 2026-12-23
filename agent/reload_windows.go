package main

import (
	"errors"
	"net"
	"os"
	"time"
)

// Windows has no exec in place: a relay there is replaced only when its agent
// is stopped and started again, which the app offers.

const oldRelayEnv = "JEANSH_AGENT_TEST_OLD_RELAY"

func reloadEvery() time.Duration { return envDuration("JEANSH_AGENT_RELOAD_EVERY", 2*time.Second) }

type upgrade struct {
	self, bad, seen string
	ready           bool
}

func newUpgrade() *upgrade    { return &upgrade{} }
func (u *upgrade) look() bool { return false }

func handover(string, net.Listener, *os.File, string) error {
	return errors.New("not on Windows")
}

func takeHandover() (*os.File, net.Listener, string, bool) { return nil, nil, "", false }
