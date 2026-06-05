import Image from "next/image";

const pillars = [
  {
    ic: "📱",
    h: "Launch from anywhere",
    p: "Start real coding jobs from your phone — before a meeting, on a commute, or boarding a flight. Your repo keeps moving while you don't.",
  },
  {
    ic: "🔁",
    h: "Autonomous loops",
    p: "Describe what you want; GoCode turns it into a plan and runs a set-and-forget loop through it — on any model you bring.",
  },
  {
    ic: "🛡️",
    h: "Sentinel watches the work",
    p: "An independent second-opinion reviewer (your choice of review model) checks every change and flags real bugs before they land.",
  },
  {
    ic: "🔔",
    h: "Stay in the loop, without watching it",
    p: "Native, source-labelled, deep-linked push notifications when a run completes, fails, needs input, or opens a PR.",
  },
  {
    ic: "🔌",
    h: "Plug-and-play tools (MCP)",
    p: "Curated, vetted agent tools out of the box — browser automation, code review, DB access, memory, docs. Bring your own, too.",
  },
  {
    ic: "🔒",
    h: "Self-hosted & isolated",
    p: "Runs on your own server. GitHub OAuth, 30-day JWT, Docker sandboxes, strict per-user isolation. Your code stays yours.",
  },
];

const featureGroups: { title: string; items: [string, string][] }[] = [
  {
    title: "Notify & sync across your devices",
    items: [
      ["GoCode Notify (cross-device push)", "A native phone notification the moment a run finishes — even from your desktop IDE."],
      ["Source-labelled, deep-linked banners", "Banners say which agent (Cursor / Claude Code / OpenCode) and tap straight into the chat."],
      ["IDE Chat Sync", "Optionally push your Cursor / Claude / OpenCode chats to GoCode and continue them on your phone."],
      ["Continue-in-GoCode", "Pick up a synced read-only IDE chat and keep going with full server tooling."],
      ["Free standalone notify utility", "@trygocode/notify — a tiny CLI that pings your phone when any AI coding session stops."],
    ],
  },
  {
    title: "Chat, Autopilot & loops",
    items: [
      ["Message-to-PRD → auto-Autopilot", "Describe what you want; it becomes a plan and an autonomous loop — the flagship flow."],
      ["Autopilot on ANY model", "Multi-step set-and-forget loops run on the model you bring — OpenAI, Google, Groq, OpenRouter, Ollama, local."],
      ["Concurrent loops", "Run multiple Autopilot loops at once across different projects."],
      ["Native clarifying questions", "When a request is genuinely ambiguous, it asks — tastefully — instead of guessing."],
      ["Learned Oracle", "A baseline decision-maker that learns your style and auto-decides in-character."],
      ["In-chat git bar + Review & Merge", "Collapsible git bar, branch indicator + tap-to-switch, PR create & merge from the chat."],
    ],
  },
  {
    title: "Tools, MCPs & integrations",
    items: [
      ["Out-of-the-box trusted MCPs", "A curated set of vetted agent tools, plug & play."],
      ["Self-provisioning MCP catalog", "Add or modify MCP servers from the app + repo; reload without redeploys."],
      ["Transport-first Add-MCP", "Add MCPs by Remote URL, stdio, or pasted JSON — with a portability gate."],
      ["Request an MCP", "Don't see a tool? Request it and we'll look at adding a server-side version."],
      ["Agent config sync / import", "Import the portable subset of your Claude / Cursor configs into your namespace."],
      ["Connect your own Obsidian / MemPalace", "Self-host any MCP and point the agent at it — read and write — host-agnostic."],
    ],
  },
  {
    title: "Git, projects & identity",
    items: [
      ["GitHub OAuth login", "Sign in with GitHub; your identity + repos flow through."],
      ["GitLab linking (multi-provider)", "Link a GitLab account for multi-provider git."],
      ["Auto-push after a prompt", "When a run finishes, GoCode can push automatically."],
      ["Pull-before-push + AI-Solve conflicts", "Rebases first and resolves conflicts intelligently before pushing."],
      ["Editable chats + sandbox recovery", "Old chats stay continuable — opening one re-warms its sandbox."],
      ["Background warmup + chat while it boots", "Start typing, dictating, or attaching photos while the sandbox warms — no blocking spinner."],
    ],
  },
  {
    title: "Knowledge, voice & privacy",
    items: [
      ["MemPalace semantic memory", "Past chats + code auto-mined so the agent recalls how you did things before."],
      ["Voice input (Whisper-grade)", "Dictate prompts straight into the composer."],
      ["Share-to-app image intake", "Share an image from any app straight into a chat."],
      ["Strict per-user isolation", "Chats, settings, secrets, MCP config, and sandboxes never cross users."],
      ["Privacy-first sync", "IDE chat sync is opt-in, double-gated, and current-session-scoped."],
      ["Self-hosted, your keys", "Bring any model and any endpoint — including local OpenAI-compatible servers."],
    ],
  },
  {
    title: "Coming soon",
    items: [
      ["Offline cache", "Read old chats and projects with zero connection — everything cached and snappy."],
      ["Offline Ask (on-device model)", "A small local model answers questions about your project on a flight. Read-only, safe."],
      ["Free cloud models, no setup", "Bring a free key (Groq / Gemini / OpenRouter) — works out of the box, no mandatory LLM setup."],
      ["Hybrid local-edit mode", "Download chosen repos and let a model edit them on-device, push when you're back online."],
    ],
  },
];

const plans = [
  {
    tag: "Free",
    amt: "$0",
    per: "",
    featured: false,
    cta: "Get started",
    points: [
      "1 GB storage",
      "All trusted MCPs",
      "Containers hibernate after 10 min idle",
      "30-day rolling history",
      "1 active Autopilot loop",
    ],
  },
  {
    tag: "Pro",
    amt: "$9",
    per: "/mo",
    featured: true,
    cta: "Start Pro",
    points: [
      "10 GB storage",
      "30-min idle-before-hibernate",
      "Unlimited history",
      "3 concurrent loops",
      "Your own private MCPs",
      "Email support",
    ],
  },
  {
    tag: "Power",
    amt: "$25",
    per: "/mo",
    featured: false,
    cta: "Go Power",
    points: [
      "100 GB storage",
      "Always-warm containers",
      "10 concurrent loops",
      "Priority queue",
      "Optional self-host bundle",
      "Priority support",
    ],
  },
];

export default function Home() {
  return (
    <>
      <nav className="nav">
        <div className="wrap nav-inner">
          <div className="brand">
            <span className="dot">&gt;</span> GoCode
          </div>
          <div className="nav-links">
            <a href="#features">Features</a>
            <a href="#how">How it works</a>
            <a href="#pricing">Pricing</a>
            <a href="#pricing" className="btn btn-primary">Start a job</a>
          </div>
        </div>
      </nav>

      <header className="hero">
        <div className="wrap">
          <div className="pill">
            <span className="live" /> Self-hosted coding agent, in your pocket
          </div>
          <h1 className="hero-title">
            Code <span className="grad">keeps moving.</span>
          </h1>
          <p className="hero-sub">
            Launch real coding jobs from your phone. GoCode connects to your
            self-hosted coding-agent server, clones your repo into a sandbox,
            runs the work, and keeps code moving while you&apos;re in meetings,
            travelling, or away from your desk.
          </p>
          <div className="hero-cta">
            <a href="#pricing" className="btn btn-primary">Start a job →</a>
            <a href="#how" className="btn btn-ghost">See how Sentinel works</a>
          </div>
          <p className="trust">
            <b>Self-hosted</b> · <b>GitHub OAuth</b> · <b>Docker sandboxes</b> ·{" "}
            <b>Any model</b> · <b>MCP-ready</b> · <b>Sentinel watched</b>
          </p>
          <div className="hero-img">
            <Image
              src="/brand/hero.png"
              alt="GoCode"
              width={2400}
              height={600}
              priority
            />
          </div>
        </div>
      </header>

      <section id="how">
        <div className="wrap">
          <div className="eyebrow">Why GoCode</div>
          <h2 className="section-title">Your repo keeps moving while you don&apos;t.</h2>
          <p className="section-lead">
            Point it at a task. Walk away. GoCode runs autonomous loops on a
            server you control, reviews the work with an independent model, and
            pings your phone the moment it&apos;s done or needs you.
          </p>
          <div className="grid">
            {pillars.map((p) => (
              <div className="card" key={p.h}>
                <div className="ic">{p.ic}</div>
                <h3>{p.h}</h3>
                <p>{p.p}</p>
              </div>
            ))}
          </div>
        </div>
      </section>

      <section id="features">
        <div className="wrap">
          <div className="eyebrow">Everything it does</div>
          <h2 className="section-title">A real coding agent — not a chat toy.</h2>
          <p className="section-lead">
            Dozens of shipped capabilities across notify, autopilot, tools, git,
            and privacy. Here&apos;s the short list.
          </p>
          {featureGroups.map((g) => (
            <div key={g.title} style={{ marginBottom: 40 }}>
              <h3 style={{ fontSize: 20, marginBottom: 10, color: "var(--mint-2)" }}>
                {g.title}
              </h3>
              <div className="featgrid">
                {g.items.map(([b, s]) => (
                  <div className="feat" key={b}>
                    <span className="check">✓</span>
                    <div>
                      <b>{b}</b>
                      <span>{s}</span>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ))}
        </div>
      </section>

      <section id="pricing">
        <div className="wrap">
          <div className="eyebrow">Pricing</div>
          <h2 className="section-title">One predictable price. No per-action metering.</h2>
          <p className="section-lead">
            A dormant account costs us almost nothing, so Free can stay free.
            Upgrade when you want more storage, always-warm containers, and more
            concurrent loops.
          </p>
          <div className="price-grid">
            {plans.map((pl) => (
              <div className={"plan" + (pl.featured ? " featured" : "")} key={pl.tag}>
                <div className="tag">{pl.tag}</div>
                <div className="amt">
                  {pl.amt}
                  <small>{pl.per}</small>
                </div>
                <ul>
                  {pl.points.map((pt) => (
                    <li key={pt}>{pt}</li>
                  ))}
                </ul>
                <a
                  href="#"
                  className={"btn " + (pl.featured ? "btn-primary" : "btn-ghost")}
                >
                  {pl.cta}
                </a>
              </div>
            ))}
          </div>
          <p className="trust" style={{ marginTop: 22 }}>
            Team / Enterprise? <a href="#" style={{ color: "var(--mint)" }}>Contact us</a> for dedicated capacity.
          </p>
        </div>
      </section>

      <section>
        <div className="wrap">
          <div className="cta-band">
            <h2 className="section-title" style={{ margin: "0 auto 12px" }}>
              Queue it before takeoff. Review it when you land.
            </h2>
            <p className="section-lead" style={{ margin: "0 auto 24px" }}>
              Start your first job in minutes on a server you control.
            </p>
            <a href="#pricing" className="btn btn-primary">Start a job →</a>
          </div>
        </div>
      </section>

      <footer>
        <div className="wrap foot-inner">
          <div className="brand" style={{ fontSize: 18 }}>
            <span className="dot">&gt;</span> GoCode
          </div>
          <div>Code keeps moving. · Self-hosted · GitHub OAuth · MCP-ready</div>
          <div>© {new Date().getFullYear()} GoCode</div>
        </div>
      </footer>
    </>
  );
}
