"""In-container import smoke for the v71 cascade overlay.

Fails the docker build (non-zero exit) if any of the three overlay modules is
missing the symbols the worker fallback-cascade runner depends on. This is the
gate that stops a stale/wrong overlay from ever reaching the live tag.
"""
import inspect
import sys

failures = []


def check(label, cond):
    if cond:
        print(f"  OK   {label}")
    else:
        print(f"  FAIL {label}")
        failures.append(label)


# 1) ralph_runner_profile: fallback accessors + normaliser ---------------------
try:
    from openhands.app_server import ralph_runner_profile as rrp

    check(
        "rrp.RUNNER_FALLBACK_FIELD == default_ralph_runner_fallback_profiles",
        getattr(rrp, "RUNNER_FALLBACK_FIELD", None)
        == "default_ralph_runner_fallback_profiles",
    )
    check("rrp.normalize_profile_list callable", callable(getattr(rrp, "normalize_profile_list", None)))
    check(
        "rrp.read_user_runner_fallback_profiles callable",
        callable(getattr(rrp, "read_user_runner_fallback_profiles", None)),
    )
    # normaliser sanity: de-dupe first-wins, drop blanks/non-str
    nl = rrp.normalize_profile_list(["a", "", "a", None, "b", 3])
    check(f"normalize_profile_list dedupes/cleans (got {nl!r})", nl == ["a", "b"])
except Exception as e:  # noqa: BLE001
    failures.append(f"import ralph_runner_profile: {e!r}")
    print(f"  FAIL import ralph_runner_profile: {e!r}")

# 2) schema: the three fallback list[str] fields -------------------------------
try:
    from openhands.server.settings.schema import Settings  # type: ignore

    fields = getattr(Settings, "model_fields", None) or getattr(Settings, "__fields__", {})
    for fld in (
        "default_ralph_runner_fallback_profiles",
        "default_ralph_oracle_fallback_profiles",
        "default_ralph_oracle_prime_fallback_profiles",
    ):
        check(f"schema.Settings has {fld}", fld in fields)
except Exception as e:  # noqa: BLE001
    # Fall back to a source-level grep if the class name differs.
    try:
        import openhands.server.settings.schema as sch  # type: ignore

        src = inspect.getsource(sch)
        for fld in (
            "default_ralph_runner_fallback_profiles",
            "default_ralph_oracle_fallback_profiles",
            "default_ralph_oracle_prime_fallback_profiles",
        ):
            check(f"schema source contains {fld}", fld in src)
    except Exception as e2:  # noqa: BLE001
        failures.append(f"import schema: {e!r} / {e2!r}")
        print(f"  FAIL import schema: {e!r} / {e2!r}")

# 3) ralph_supervisor: resolves worker fallbacks + passes the init flag --------
try:
    from openhands.server.services import ralph_supervisor as sup

    src = inspect.getsource(sup)
    check("supervisor references fallback_profiles", "fallback_profiles" in src)
    check(
        "supervisor passes --worker-fallback-profiles",
        "--worker-fallback-profiles" in src,
    )
    check(
        "supervisor._resolve_ralph_profiles exists",
        hasattr(sup, "RalphSupervisor")
        and hasattr(sup.RalphSupervisor, "_resolve_ralph_profiles")
        or "_resolve_ralph_profiles" in src,
    )
except Exception as e:  # noqa: BLE001
    failures.append(f"import ralph_supervisor: {e!r}")
    print(f"  FAIL import ralph_supervisor: {e!r}")

if failures:
    print("\nv71 cascade overlay smoke FAILED:")
    for f in failures:
        print(f"  - {f}")
    sys.exit(1)

print("\nv71 cascade overlay smoke OK — fallback accessors, schema fields, supervisor wiring all present.")
