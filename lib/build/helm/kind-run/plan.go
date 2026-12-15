package main

import (
	"path/filepath"
)

type Step struct {
	Phase string   `json:"phase"`
	Argv  []string `json:"argv"`
}

type Plan struct {
	Create   []Step `json:"create"`
	Install  []Step `json:"install"`
	Diagnose []Step `json:"diagnose"`
	Delete   []Step `json:"delete"`
}

func (c Config) Plan(work string, loadable func(string) string) Plan {
	kubeconfig := filepath.Join(work, "kubeconfig")
	create := []string{"kind", "create", "cluster", "--name", c.Cluster, "--kubeconfig", kubeconfig, "--wait", "120s"}
	if c.NodeImage != "" {
		create = append(create, "--image", c.NodeImage)
	}
	p := Plan{Create: []Step{{Phase: "create", Argv: create}}}
	for _, img := range c.Images {
		p.Create = append(p.Create, Step{Phase: "load", Argv: []string{"kind", "load", "image-archive", loadable(img), "--name", c.Cluster}})
	}
	namespaces := []string{}
	seen := map[string]bool{}
	for _, r := range c.Releases {
		argv := []string{
			"helm", "upgrade", "--install", r.Name, r.Chart,
			"--namespace", r.Namespace, "--create-namespace",
			"--kubeconfig", kubeconfig, "--wait", "--timeout", c.timeout(),
		}
		for _, v := range r.Values {
			argv = append(argv, "--values", v)
		}
		p.Install = append(p.Install, Step{Phase: "install", Argv: argv})
		if !seen[r.Namespace] {
			seen[r.Namespace] = true
			namespaces = append(namespaces, r.Namespace)
		}
	}
	p.Diagnose = append(p.Diagnose,
		Step{Phase: "diagnose", Argv: []string{"kubectl", "--kubeconfig", kubeconfig, "get", "pods", "--all-namespaces", "-o", "wide"}},
		Step{Phase: "diagnose", Argv: []string{"kubectl", "--kubeconfig", kubeconfig, "get", "events", "--all-namespaces", "--sort-by", ".lastTimestamp"}},
	)
	for _, ns := range namespaces {
		p.Diagnose = append(p.Diagnose,
			Step{Phase: "diagnose", Argv: []string{"kubectl", "--kubeconfig", kubeconfig, "describe", "pods", "--namespace", ns}},
			Step{Phase: "diagnose", Argv: []string{"kubectl", "--kubeconfig", kubeconfig, "logs", "--namespace", ns, "--all-containers", "--prefix", "--ignore-errors", "--tail", "200", "--selector", "app.kubernetes.io/instance"}},
		)
	}
	p.Diagnose = append(p.Diagnose, Step{Phase: "diagnose", Argv: []string{"kind", "export", "logs", filepath.Join(work, "kind-logs"), "--name", c.Cluster}})
	if !c.Keep {
		p.Delete = []Step{{Phase: "delete", Argv: []string{"kind", "delete", "cluster", "--name", c.Cluster, "--kubeconfig", kubeconfig}}}
	}
	return p
}
