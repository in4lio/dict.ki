#!/bin/zsh
# Makes git run scripts/check-public.sh before every push of this repository. Run once after cloning.
cd "$(dirname "$0")/.."
HOOK=.git/hooks/pre-push
cat > $HOOK <<'HOOK'
#!/bin/zsh
# Installed by scripts/install-hooks.sh: nothing private may be pushed to the public repository.
exec "$(git rev-parse --show-toplevel)/scripts/check-public.sh"
HOOK
chmod +x $HOOK
echo "installed $HOOK"
