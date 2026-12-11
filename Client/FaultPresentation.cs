using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;

namespace CmccConnect
{
    internal sealed partial class MainWindow
    {
        private TextBox faultSearch;
        private ComboBox faultFilter;
        private int faultFilterIndex;
        private string faultFilterText="";
        private bool MatchesFault(Fault item)
        {
            if(faultFilterIndex==1 && !item.Verified)return false;
            if(faultFilterIndex==2 && !item.NeedsAttention)return false;
            if(faultFilterIndex==3 && item.Verified)return false;
            if(faultFilterIndex==4 && !item.Imported)return false;
            var key=faultFilterText.Trim();
            return key.Length==0 || (item.Display+" "+item.Context+" "+item.Note).IndexOf(key,StringComparison.CurrentCultureIgnoreCase)>=0;
        }

        private DataTemplate FaultTemplate()
        {
            var row=new FrameworkElementFactory(typeof(DockPanel));
            var marker=new FrameworkElementFactory(typeof(TextBlock));
            marker.SetValue(TextBlock.FontFamilyProperty,new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"));
            marker.SetValue(TextBlock.FontSizeProperty,14d);
            marker.SetValue(TextBlock.WidthProperty,26d);
            marker.SetValue(TextBlock.ForegroundProperty,Accent);
            marker.SetValue(TextBlock.VerticalAlignmentProperty,VerticalAlignment.Center);
            marker.SetBinding(TextBlock.TextProperty,new Binding("StatusGlyph"));
            row.AppendChild(marker);
            var detail=new FrameworkElementFactory(typeof(StackPanel));
            var title=new FrameworkElementFactory(typeof(TextBlock));
            title.SetValue(TextBlock.FontWeightProperty,FontWeights.SemiBold);
            title.SetValue(TextBlock.TextWrappingProperty,TextWrapping.Wrap);
            title.SetBinding(TextBlock.TextProperty,new Binding("Title"));
            detail.AppendChild(title);
            var caption=new FrameworkElementFactory(typeof(TextBlock));
            caption.SetValue(TextBlock.ForegroundProperty,Muted);
            caption.SetValue(TextBlock.FontSizeProperty,11d);
            caption.SetValue(TextBlock.TextWrappingProperty,TextWrapping.Wrap);
            caption.SetBinding(TextBlock.TextProperty,new Binding("Context"));
            detail.AppendChild(caption);row.AppendChild(detail);
            return new DataTemplate(typeof(Fault)) { VisualTree=row };
        }
    }
}
