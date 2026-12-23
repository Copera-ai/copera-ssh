using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Ssh;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sessions;

/// <summary>What the connecting screen asks or says at each moment.</summary>
internal static class QuestionPanels
{
    public static QuestionPanel For(MainModel main, IConnectionScreen session)
    {
        if (session.NeedsUsername)
        {
            return Username(session);
        }

        if (session.HostKeyChange is { } change)
        {
            return ChangedHostKey(session, change);
        }

        if (session.Failure is { } failure)
        {
            return Failure(main, session, failure);
        }

        var panel = session.Prompts.Pending switch
        {
            PromptBroker.HostKeyQuestion question => HostKey(session.Prompts, question.Key),
            PromptBroker.SecretQuestion question => Secret(session, question.Prompt),
            _ => new QuestionPanel(""),
        };
        panel.AddLeft("Close", session.Leave);
        return panel.WithButtons();
    }

    private static QuestionPanel Username(IConnectionScreen session)
    {
        var panel = new QuestionPanel("Who do you sign in as?");
        var name = panel.AddField("Username", isSecret: false);
        void Send(bool save)
        {
            if (name().NonBlank() is not null)
            {
                Guarded.Run(() => session.ProvideUsernameAsync(name(), save));
            }
        }

        panel.AddLeft("Close", session.Leave);
        if (session.IsSavedHost)
        {
            panel.AddRight("Continue", () => Send(save: false));
            panel.AddDefault("Continue and save", () => Send(save: true));
        }
        else
        {
            panel.AddDefault("Continue", () => Send(save: false));
        }

        return panel.WithButtons();
    }

    private static QuestionPanel ChangedHostKey(IConnectionScreen session, HostKeyChange change)
    {
        var panel = new QuestionPanel("The host key has changed", isProblem: true);
        panel.AddText(
            $"{change.Host} presented a different {change.KeyType} key than the one you trusted. The server may have been reinstalled, "
            + "or someone may be intercepting the connection. Only continue if you know why the key changed.");
        panel.AddValue("Trusted fingerprint", change.ExpectedFingerprint);
        panel.AddValue("Presented fingerprint", change.PresentedFingerprint);
        panel.AddRight("Remove old key and continue", () => Guarded.Run(session.ReplaceHostKeyAsync));
        panel.AddDefault("Close", session.Leave); // The safe answer is the easy one.
        return panel.WithButtons();
    }

    private static QuestionPanel Failure(MainModel main, IConnectionScreen session, FailureText failure)
    {
        var panel = new QuestionPanel(failure.Title, isProblem: true);
        panel.AddText(failure.Detail);
        panel.AddLeft("Close", session.Leave);
        if (session.Target is SessionTarget.SavedHost host)
        {
            panel.AddLeft("Edit host", () => Guarded.Run(() => main.EditHostAsync(host)));
        }

        void StartOver() => Guarded.Run(session.StartAsync);
        if (session.OffersLegacyAlgorithms)
        {
            panel.AddText("Legacy algorithms are older and weaker. They would be turned on for this host only.", "SecondaryTextStyle");
            panel.AddRight("Start over", StartOver);
            panel.AddDefault("Enable legacy and retry", session.EnableLegacyAlgorithms);
        }
        else
        {
            panel.AddDefault("Start over", StartOver);
        }

        return panel.WithButtons();
    }

    private static QuestionPanel HostKey(PromptBroker prompts, UnknownHostKey key)
    {
        var panel = new QuestionPanel("New host key") { IsCareful = true };
        panel.AddText(key.OtherTypesKnown
            ? $"You trust another key of {key.Host}, but the server did not offer it. Check this fingerprint before you trust it."
            : $"This is the first connection to {key.Host}. Check the fingerprint before you trust it.");
        panel.AddValue($"{key.KeyType} fingerprint", key.Fingerprint);
        panel.AddText("Add it to the known hosts to skip this question next time.", "SecondaryTextStyle");
        panel.AddRight("Continue", () => prompts.Decide(HostKeyDecision.TrustOnce));
        panel.AddDefault("Add and continue", () => prompts.Decide(HostKeyDecision.TrustAndSave));
        return panel;
    }

    private static QuestionPanel Secret(IConnectionScreen session, AuthPrompt prompt)
    {
        var text = ConnectionText.For(prompt);
        var panel = new QuestionPanel(text.Title);
        panel.AddText(text.Message);
        var answer = panel.AddField(text.Field, text.IsSecret);
        panel.AddText(text.Error, "ErrorTextStyle");
        CheckBox? save = null;
        if (prompt is AuthPrompt.Password && session.IsSavedHost)
        {
            save = new CheckBox { Content = "Save password to host" };
            panel.Children.Add(save);
        }

        panel.AddDefault(text.Action, () => session.Answer(answer(), save?.IsChecked == true));
        return panel;
    }
}
