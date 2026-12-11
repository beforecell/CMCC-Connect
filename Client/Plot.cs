using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Media;

namespace CmccConnect
{
    internal sealed class Plot : FrameworkElement
    {
        internal Report Report;
        internal Func<Sample, double?> Value, Second;
        internal Brush Axis, Label, Line, Other;
        internal string Unit;
        internal double? Maximum;
        protected override void OnRender(DrawingContext context)
        {
            base.OnRender(context);
            if (ActualWidth < 120 || ActualHeight < 45) return;
            var first = new Rect(57, 8, ActualWidth - 71, ActualHeight - 36);
            if (Report == null || Report.Until <= Report.From || Value == null)
            {
                Text(context, "暂无采样", new Point(first.X, first.Y + 14), Label);
                return;
            }
            int count = Math.Max(24, Math.Min(180, (int)first.Width / 5));
            var sums = new double[count]; var totals = new int[count];
            var seconds = new double[count]; var totals2 = new int[count];
            double span = (Report.Until - Report.From).TotalSeconds;
            foreach (var sample in Report.Samples)
            {
                double position = (sample.At - Report.From).TotalSeconds / span;
                if (position < 0 || position > 1) continue;
                int index = Math.Min(count-1, (int)(position * count));
                var value = Value(sample);
                if (value.HasValue) { sums[index] += value.Value; totals[index]++; }
                var second = Second == null ? null : Second(sample);
                if (second.HasValue) { seconds[index] += second.Value; totals2[index]++; }
            }
            if (totals.Sum() == 0 && totals2.Sum() == 0)
            {
                Text(context, "当前时段暂无有效采样", new Point(first.X, first.Y + 14), Label);
                return;
            }
            double high = Maximum ?? Math.Max(1, Math.Max(Peak(sums, totals), Peak(seconds, totals2)) * 1.15);
            for (int i = 0; i <= 3; i++)
            {
                double y = first.Bottom - i * first.Height / 3;
                context.DrawLine(new Pen(Axis, 1), new Point(first.X, y), new Point(first.Right, y));
                Text(context, (i * high / 3).ToString(high >= 10 ? "0" : "0.0") + Unit, new Point(0, y - 8), Label);
            }
            Series(context, first, sums, totals, high, Line);
            if (Second != null) Series(context, first, seconds, totals2, high, Other);
            string format = span >= 20*3600 ? "MM-dd HH:mm" : "HH:mm";
            Text(context, Strings.At(Report.From, format), new Point(first.X, first.Bottom + 8), Label);
            Text(context, Strings.At(Report.Until, format), new Point(first.Right - (span >= 20*3600 ? 70 : 34), first.Bottom + 8), Label);
        }
        private static double Peak(double[] sums, int[] counts)
        {
            double peak = 0;
            for (int i = 0; i < sums.Length; i++) if (counts[i] > 0) peak = Math.Max(peak, sums[i] / counts[i]);
            return peak;
        }
        private static void Series(DrawingContext context, Rect rect, double[] sums, int[] counts, double high, Brush brush)
        {
            var pen = new Pen(brush, 2);
            Point? previous = null;
            for (int i = 0; i < sums.Length; i++)
            {
                if (counts[i] == 0) { previous = null; continue; }
                var point = new Point(rect.Left + (i + 0.5) * rect.Width / sums.Length,
                    rect.Bottom - Math.Min(high, Math.Max(0, sums[i] / counts[i])) * rect.Height / high);
                if (previous.HasValue) context.DrawLine(pen, previous.Value, point);
                else context.DrawEllipse(brush, null, point, 2, 2);
                previous = point;
            }
        }
        private static void Text(DrawingContext context, string value, Point point, Brush brush)
        {
            context.DrawText(new FormattedText(value, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                new Typeface("Microsoft YaHei UI"), 10, brush, 1.0), point);
        }
    }
}
