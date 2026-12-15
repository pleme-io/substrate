package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"regexp"
	"strings"
	"time"
)

type Release struct {
	Name      string   `json:"name"`
	Namespace string   `json:"namespace"`
	Chart     string   `json:"chart"`
	Values    []string `json:"values"`
}

type Config struct {
	Cluster   string    `json:"cluster"`
	NodeImage string    `json:"nodeImage"`
	Images    []string  `json:"images"`
	Releases  []Release `json:"releases"`
	Timeout   string    `json:"timeout"`
	Keep      bool      `json:"keep"`
	Artifacts string    `json:"artifacts"`
}

var dnsLabel = regexp.MustCompile(`^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$`)

func LoadConfig(path string) (Config, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return Config{}, fmt.Errorf("read config %s: %w", path, err)
	}
	dec := json.NewDecoder(strings.NewReader(string(raw)))
	dec.DisallowUnknownFields()
	var c Config
	if err := dec.Decode(&c); err != nil {
		return Config{}, fmt.Errorf("config %s: %w", path, err)
	}
	return c, c.Validate()
}

func (c Config) Validate() error {
	var errs []error
	if !dnsLabel.MatchString(c.Cluster) {
		errs = append(errs, fmt.Errorf("cluster %q must be a DNS label", c.Cluster))
	}
	if len(c.Releases) == 0 {
		errs = append(errs, errors.New("releases must name at least one chart"))
	}
	seen := map[string]bool{}
	for i, r := range c.Releases {
		if !dnsLabel.MatchString(r.Name) {
			errs = append(errs, fmt.Errorf("releases[%d].name %q must be a DNS label", i, r.Name))
		}
		if !dnsLabel.MatchString(r.Namespace) {
			errs = append(errs, fmt.Errorf("releases[%d].namespace %q must be a DNS label", i, r.Namespace))
		}
		if r.Chart == "" {
			errs = append(errs, fmt.Errorf("releases[%d].chart is empty", i))
		}
		key := r.Namespace + "/" + r.Name
		if seen[key] {
			errs = append(errs, fmt.Errorf("releases[%d] %s is declared twice", i, key))
		}
		seen[key] = true
	}
	for i, img := range c.Images {
		if img == "" {
			errs = append(errs, fmt.Errorf("images[%d] is empty", i))
		}
	}
	if _, err := time.ParseDuration(c.timeout()); err != nil {
		errs = append(errs, fmt.Errorf("timeout %q: %w", c.Timeout, err))
	}
	return errors.Join(errs...)
}

func (c Config) timeout() string {
	if c.Timeout == "" {
		return "300s"
	}
	return c.Timeout
}
