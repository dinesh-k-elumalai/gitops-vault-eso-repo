# Contributing to GitOps Vault ESO

Thank you for your interest in contributing! This document provides guidelines for contributing to this project.

## How to Contribute

### Reporting Issues

- Search existing issues before creating a new one
- Provide detailed reproduction steps
- Include your environment details (K8s version, Vault version, ESO version)
- Add relevant logs and error messages

### Submitting Changes

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Make your changes
4. Test thoroughly in a local environment
5. Commit with clear messages (`git commit -m 'Add amazing feature'`)
6. Push to your fork (`git push origin feature/amazing-feature`)
7. Open a Pull Request

### Pull Request Guidelines

- Include a clear description of changes
- Reference any related issues
- Add tests if applicable
- Update documentation
- Ensure all scripts are executable (`chmod +x`)
- Follow existing code style

### Testing Changes

```bash
# Test local deployment
./scripts/setup-kind-cluster.sh
./scripts/deploy-vault-dev.sh
./scripts/install-eso.sh

# Run validation
./scripts/validate-setup.sh
```

## Code Style

### Shell Scripts
- Use `set -euo pipefail` at the beginning
- Add comments for complex logic
- Include usage instructions
- Handle errors gracefully

### Kubernetes Manifests
- Use proper indentation (2 spaces)
- Include helpful comments
- Add resource limits
- Follow security best practices

### Documentation
- Use clear, concise language
- Include examples
- Update table of contents
- Test all commands

## Development Setup

1. Install required tools:
   - Docker/Podman
   - kubectl
   - helm
   - kind

2. Clone the repository:
   ```bash
   git clone https://github.com/your-org/gitops-vault-eso.git
   cd gitops-vault-eso
   ```

3. Create development cluster:
   ```bash
   ./scripts/setup-kind-cluster.sh
   ```

## Release Process

1. Update version numbers
2. Update CHANGELOG.md
3. Create and push tag
4. Create GitHub release

## Community

- Be respectful and inclusive
- Help others learn
- Share knowledge
- Provide constructive feedback

## License

By contributing, you agree that your contributions will be licensed under the MIT License.
