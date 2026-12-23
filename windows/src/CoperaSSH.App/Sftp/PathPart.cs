using CoperaSSH.Sftp;

namespace CoperaSSH.App.Sftp;

/// <summary>One step of the path. The breadcrumb bar reads <see cref="ToString"/> aloud as the name of its button.</summary>
public sealed record PathPart(string Name, string Path)
{
    public PathPart(Breadcrumb crumb)
        : this(crumb.Name, crumb.Path)
    {
    }

    public override string ToString() => Name;
}
