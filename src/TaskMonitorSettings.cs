namespace CodexRateMonitorNative
{
    internal sealed class TaskMonitorSettings
    {
        public bool Enabled { get; set; }
        public bool NotifyOnCompletion { get; set; }
        public bool NotifyOnAttention { get; set; }

        public TaskMonitorSettings()
        {
            Enabled = true;
            NotifyOnCompletion = true;
            NotifyOnAttention = true;
        }

        public TaskMonitorSettings Clone()
        {
            return new TaskMonitorSettings
            {
                Enabled = Enabled,
                NotifyOnCompletion = NotifyOnCompletion,
                NotifyOnAttention = NotifyOnAttention
            };
        }
    }
}
