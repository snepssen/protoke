using System.IO;
using System.Windows.Media;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>Plays the prepared sound with the player that belongs to Windows. The file is a copy of its own.</summary>
internal sealed class SoundPlayer : IPlayback
{
    private readonly MediaPlayer player = new();
    private readonly string file;
    private readonly double duration;
    private double wanted;
    private double rate;
    private bool ready;

    public event Action? Changed;

    public SoundPlayer(string file, double duration, double position, double rate)
    {
        (this.file, this.duration, wanted, this.rate) = (file, duration, position, rate);
        player.MediaOpened += (_, _) =>
        {
            ready = true;
            Seek(wanted);
            player.SpeedRatio = this.rate;
            if (Playing) player.Play();
        };
        player.MediaEnded += (_, _) =>
        {
            Pause();
            wanted = this.duration;
            Changed?.Invoke();
        };
        player.MediaFailed += (_, e) =>
        {
            (Playing, Error) = (false, $"The song cannot be played here. {e.ErrorException?.Message}");
            Changed?.Invoke();
        };
        player.Open(new Uri(file));
    }

    public bool Playing { get; private set; }
    public string? Error { get; private set; }
    public double Position => ready && Playing ? Math.Min(duration, player.Position.TotalSeconds) : wanted;

    public void Play()
    {
        Playing = true;
        if (!ready) return;
        player.Position = TimeSpan.FromSeconds(wanted);
        player.Play();
        player.SpeedRatio = rate; // Playing sets it back.
    }

    public void Pause()
    {
        wanted = Position;
        Playing = false;
        player.Pause();
    }

    public void Seek(double seconds)
    {
        wanted = Math.Clamp(seconds, 0, duration);
        if (ready) player.Position = TimeSpan.FromSeconds(wanted);
    }

    public void SetRate(double value)
    {
        rate = value;
        if (ready) player.SpeedRatio = value;
    }

    public void Dispose()
    {
        Playing = false;
        player.Close();
        try { File.Delete(file); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // The engine's folder goes with it.
    }
}
