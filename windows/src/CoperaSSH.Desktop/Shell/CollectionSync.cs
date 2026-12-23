using System.Collections.ObjectModel;

namespace CoperaSSH.Desktop;

public static class CollectionSync
{
    /// <summary>
    /// Turns <paramref name="target"/> into <paramref name="wanted"/> with the smallest set of moves, inserts, removals and
    /// replacements, so a list on screen keeps its scroll position and focus.
    /// </summary>
    public static void Update<T, TKey>(ObservableCollection<T> target, IReadOnlyList<T> wanted, Func<T, TKey> key)
        where TKey : notnull
    {
        ArgumentNullException.ThrowIfNull(target);
        ArgumentNullException.ThrowIfNull(wanted);
        ArgumentNullException.ThrowIfNull(key);
        var keys = wanted.Select(key).ToHashSet();
        for (var index = target.Count - 1; index >= 0; index--)
        {
            if (!keys.Contains(key(target[index])))
            {
                target.RemoveAt(index);
            }
        }

        for (var index = 0; index < wanted.Count; index++)
        {
            var item = wanted[index];
            var current = index;
            while (current < target.Count && !key(target[current]).Equals(key(item)))
            {
                current++;
            }

            if (current == target.Count)
            {
                target.Insert(index, item);
                continue;
            }

            if (current != index)
            {
                target.Move(current, index);
            }

            if (!EqualityComparer<T>.Default.Equals(target[index], item))
            {
                target[index] = item;
            }
        }
    }
}
