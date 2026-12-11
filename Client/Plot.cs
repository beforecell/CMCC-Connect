using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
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
        private int hoverSample=-2;
        internal Plot()
        {
            ToolTipService.SetInitialShowDelay(this,200);
            MouseMove+=delegate(object sender,System.Windows.Input.MouseEventArgs e){UpdateTooltip(e.GetPosition(this).X);};
            MouseLeave+=delegate { hoverSample=-2; ToolTip=null; };
        }
        internal void UpdateData(Report report)
        {
            Report=report;hoverSample=-2;ToolTip=null;InvalidateVisual();
        }
        private void UpdateTooltip(double x)
        {
            if(Report==null || Report.Samples.Count==0 || ActualWidth<120 || x<57 || x>ActualWidth-14)return;
            var at=Report.From.AddSeconds((Report.Until-Report.From).TotalSeconds*(x-57)/(ActualWidth-71));
            int first=0, last=Report.Samples.Count-1;
            while(first<last)
            {
                int mid=(first+last)/2;
                if(Report.Samples[mid].At<at)first=mid+1;else last=mid;
            }
            if(first>0 && Math.Abs((Report.Samples[first-1].At-at).TotalSeconds)<Math.Abs((Report.Samples[first].At-at).TotalSeconds))first--;
            var sample=Report.Samples[first];
            bool present=sample.At>=Report.From && sample.At<=Report.Until && Math.Abs((sample.At-at).TotalSeconds)<=Math.Max(5,sample.Every*.5);
            int index=present?first:-1;
            if(hoverSample==index)return;
            hoverSample=index;
            var value=present?Value(sample):null;
            ToolTip=!value.HasValue?"此时段无有效采样":Strings.At(sample.At,"MM-dd HH:mm:ss")+" · "+
                (Second==null?Strings.Number(value,Unit):"下载 "+Strings.Number(value,Unit)+" / 上传 "+Strings.Number(Second(sample),Unit));
        }
        protected override void OnRender(DrawingContext context)
        {
            base.OnRender(context);
            if (ActualWidth < 120 || ActualHeight < 45) return;
            context.DrawRectangle(Brushes.Transparent,null,new Rect(RenderSize));
            var first = new Rect(57, 8, ActualWidth - 71, ActualHeight - 36);
            if (Report == null || Report.Until <= Report.From || Value == null)
            {
                Text(context, "暂无采样", new Point(first.X, first.Y + 14), Label);
                return;
            }
            int count = Math.Max(24, Math.Min(180, (int)first.Width / 5));
            var firstSeries = new Bucket[count]; var secondSeries = new Bucket[count];
            var breaks=new bool[count];
            Sample previous=null;
            double span = (Report.Until - Report.From).TotalSeconds;
            foreach (var sample in Report.Samples)
            {
                double position = (sample.At - Report.From).TotalSeconds / span;
                if (position < 0 || position > 1) continue;
                int index = Math.Min(count-1, (int)(position * count));
                var value = Value(sample);
                if(previous!=null && (sample.Pid!=previous.Pid || (sample.At-previous.At).TotalSeconds>previous.Every+14))breaks[index]=true;
                previous=sample;
                firstSeries[index].Add(value);
                var second = Second == null ? null : Second(sample);
                secondSeries[index].Add(second);
            }
            if (!firstSeries.Any(b=>b.Count>0) && !secondSeries.Any(b=>b.Count>0))
            {
                Text(context, "当前时段暂无有效采样", new Point(first.X, first.Y + 14), Label);
                return;
            }
            double high = Maximum ?? Math.Max(1, Math.Max(firstSeries.Max(b=>b.High), secondSeries.Max(b=>b.High)) * 1.15);
            for (int i = 0; i <= 3; i++)
            {
                double y = first.Bottom - i * first.Height / 3;
                context.DrawLine(new Pen(Axis, 1), new Point(first.X, y), new Point(first.Right, y));
                Text(context, (i * high / 3).ToString(high >= 10 ? "0" : "0.0") + Unit, new Point(0, y - 8), Label);
            }
            Series(context, first, firstSeries, breaks, high, Line);
            if (Second != null) Series(context, first, secondSeries, breaks, high, Other);
            string format = span >= 20*3600 ? "MM-dd HH:mm" : "HH:mm";
            Text(context, Strings.At(Report.From, format), new Point(first.X, first.Bottom + 8), Label);
            Text(context, Strings.At(Report.Until, format), new Point(first.Right - (span >= 20*3600 ? 70 : 34), first.Bottom + 8), Label);
        }
        private struct Bucket
        {
            internal double Sum, Low, High;
            internal int Count;
            internal void Add(double? value)
            {
                if(!value.HasValue)return;
                double n=value.Value;
                Low=Count==0?n:Math.Min(Low,n); High=Count==0?n:Math.Max(High,n); Sum+=n; Count++;
            }
        }
        private static void Series(DrawingContext context, Rect rect, Bucket[] buckets,bool[] breaks,double high, Brush brush)
        {
            var pen = new Pen(brush, 1.6);
            var variation=new Pen(brush,.8);
            Func<double,double> y=value=>rect.Bottom-Math.Min(high,Math.Max(0,value))*rect.Height/high;
            Point? previous = null;
            for (int i = 0; i < buckets.Length; i++)
            {
                var bucket=buckets[i];
                if (bucket.Count == 0) { previous = null; continue; }
                if(breaks[i])previous=null;
                var x=rect.Left + (i + 0.5) * rect.Width / buckets.Length;
                var point=new Point(x,y(bucket.Sum/bucket.Count));
                if(bucket.Low<bucket.High)context.DrawLine(variation,new Point(x,y(bucket.Low)),new Point(x,y(bucket.High)));
                if (previous.HasValue) context.DrawLine(pen, previous.Value, point);
                else context.DrawEllipse(brush, null, point, 2, 2);
                previous = point;
            }
        }
        private void Text(DrawingContext context, string value, Point point, Brush brush)
        {
            context.DrawText(new FormattedText(value, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
                new Typeface("Microsoft YaHei UI"), 10, brush, VisualTreeHelper.GetDpi(this).PixelsPerDip), point);
        }
    }
}
