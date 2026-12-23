namespace CoperaSSH.Sftp;

/// <summary>Paths of a server: always separated by <c>/</c>, whatever this PC uses.</summary>
public static class RemotePath
{
    public const string Root = "/";

    public static string Join(string directory, string name)
    {
        ArgumentNullException.ThrowIfNull(directory);
        return directory.EndsWith('/') ? directory + name : $"{directory}/{name}";
    }

    /// <summary><c>/</c> for the root.</summary>
    public static string GetName(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        var trimmed = path.TrimEnd('/');
        return trimmed.Length == 0 ? Root : trimmed[(trimmed.LastIndexOf('/') + 1)..];
    }

    /// <summary>The root is its own parent.</summary>
    public static string GetParent(string path)
    {
        var normal = Normalize(path);
        var slash = normal.LastIndexOf('/');
        return slash <= 0 ? Root : normal[..slash];
    }

    /// <summary>Removes <c>//</c>, <c>.</c> and <c>..</c> by text alone. The result is absolute.</summary>
    public static string Normalize(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        List<string> parts = [];
        foreach (var part in path.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == ".." && parts.Count > 0)
            {
                parts.RemoveAt(parts.Count - 1);
            }
            else if (part is not ("." or ".."))
            {
                parts.Add(part);
            }
        }

        return Root + string.Join('/', parts);
    }

    /// <summary><c>/a/b</c> gives <c>/</c>, <c>a</c> and <c>b</c>.</summary>
    public static IReadOnlyList<Breadcrumb> GetBreadcrumbs(string path)
    {
        List<Breadcrumb> crumbs = [new(Root, Root)];
        foreach (var part in Normalize(path).Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            crumbs.Add(new Breadcrumb(part, Join(crumbs[^1].Path, part)));
        }

        return crumbs;
    }

    /// <summary>Why a name cannot be used on a server; <c>null</c> when it can.</summary>
    public static string? GetNameProblem(string name)
    {
        ArgumentNullException.ThrowIfNull(name);
        return name switch
        {
            "" => "The name cannot be empty.",
            "." or ".." => $"“{name}” is not a valid name.",
            _ when name.Contains('/') => "The name cannot contain “/”.",
            _ when name.Contains('\0') => "The name contains a character that is not allowed.",
            _ => null,
        };
    }
}
