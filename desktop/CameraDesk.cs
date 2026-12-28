using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace IOSCameraDesk {
    sealed class Camera {
        public string Ip, Name;
        public bool Live;
    }
    static class Network {
        static readonly byte[] Query=Encoding.ASCII.GetBytes("IOSCAMERA_DISCOVER_V1");
        public static bool Local(string text) {
            IPAddress ip;
            if(!IPAddress.TryParse(text,out ip) || ip.AddressFamily!=AddressFamily.InterNetwork || ip.ToString()!=text) return false;
            byte[] b=ip.GetAddressBytes();
            return b[0]==10 || b[0]==127 || (b[0]==192 && b[1]==168) || (b[0]==172 && b[1]>=16 && b[1]<=31) || (b[0]==169 && b[1]==254);
        }
        public static List<Camera> Scan() {
            var targets=new HashSet<string>(); targets.Add("255.255.255.255");
            foreach(var nic in NetworkInterface.GetAllNetworkInterfaces()) {
                if(nic.OperationalStatus!=OperationalStatus.Up || nic.NetworkInterfaceType==NetworkInterfaceType.Loopback || nic.NetworkInterfaceType==NetworkInterfaceType.Tunnel) continue;
                try {
                    foreach(var u in nic.GetIPProperties().UnicastAddresses) {
                        if(u.Address.AddressFamily!=AddressFamily.InterNetwork || u.IPv4Mask==null || !Local(u.Address.ToString())) continue;
                        byte[] a=u.Address.GetAddressBytes(), m=u.IPv4Mask.GetAddressBytes();
                        for(int i=0;i<4;i++) a[i]=(byte)(a[i] | (byte)~m[i]);
                        targets.Add(new IPAddress(a).ToString());
                    }
                } catch { }
            }
            var found=new Dictionary<string,Camera>(); var json=new JavaScriptSerializer();
            using(var udp=new UdpClient(new IPEndPoint(IPAddress.Any,0))) {
                udp.EnableBroadcast=true; udp.Client.ReceiveTimeout=160;
                var clock=Stopwatch.StartNew(); long next=0;
                while(clock.ElapsedMilliseconds<3000) {
                    if(clock.ElapsedMilliseconds>=next) {
                        foreach(string target in targets) try { udp.Send(Query,Query.Length,new IPEndPoint(IPAddress.Parse(target),8081)); } catch(SocketException) { }
                        next=clock.ElapsedMilliseconds+700;
                    }
                    try {
                        var remote=new IPEndPoint(IPAddress.Any,0); byte[] data=udp.Receive(ref remote);
                        string ip=remote.Address.ToString(); if(data.Length>1024 || !Local(ip)) continue;
                        var obj=json.Deserialize<Dictionary<string,object>>(Encoding.UTF8.GetString(data));
                        if(!obj.ContainsKey("app") || Convert.ToString(obj["app"])!="ioscamera" || Convert.ToInt32(obj["version"])!=1 || Convert.ToInt32(obj["port"])!=8080) continue;
                        found[ip]=new Camera { Ip=ip, Name=Convert.ToString(obj["name"]), Live=Convert.ToBoolean(obj["live"]) };
                    } catch(SocketException) { } catch(ArgumentException) { } catch(InvalidOperationException) { } catch(KeyNotFoundException) { } catch(FormatException) { }
                }
            }
            // iOS uses local TCP discovery, avoiding Apple's restricted broadcast entitlement.
            var addresses=new HashSet<string>();
            foreach(var nic in NetworkInterface.GetAllNetworkInterfaces()) {
                if(nic.OperationalStatus!=OperationalStatus.Up || nic.NetworkInterfaceType==NetworkInterfaceType.Loopback || nic.NetworkInterfaceType==NetworkInterfaceType.Tunnel) continue;
                try { foreach(var u in nic.GetIPProperties().UnicastAddresses) {
                    if(u.Address.AddressFamily!=AddressFamily.InterNetwork || !Local(u.Address.ToString()) || u.Address.ToString().StartsWith("127.")) continue;
                    string prefix=String.Join(".",u.Address.ToString().Split('.').Take(3).ToArray());
                    for(int i=1;i<255;i++) { string ip=prefix+"."+i; if(!found.ContainsKey(ip)) addresses.Add(ip); }
                } } catch { }
            }
            var gate=new object();
            System.Threading.Tasks.Parallel.ForEach(addresses,new System.Threading.Tasks.ParallelOptions { MaxDegreeOfParallelism=24 }, ip=>{
                try {
                    var req=(HttpWebRequest)WebRequest.Create("http://"+ip+":8080/");
                    req.Proxy=null; req.Timeout=450; req.ReadWriteTimeout=450; req.KeepAlive=false;
                    using(var res=(HttpWebResponse)req.GetResponse()) using(var stream=res.GetResponseStream()) {
                        byte[] b=new byte[2048]; int count=stream.Read(b,0,b.Length);
                        string text=Encoding.UTF8.GetString(b,0,count);
                        if(text.IndexOf("IOS CAMERA",StringComparison.OrdinalIgnoreCase)<0) return;
                        var cam=new Camera { Ip=ip, Name=res.Headers["X-IOSCamera"]=="1" ? "IOS Camera iPhone" : "IOS Camera Android",
                            Live=res.Headers["X-Camera-Live"]=="1" };
                        lock(gate) found[ip]=cam;
                    }
                } catch { }
            });
            return found.Values.OrderBy(c=>c.Ip,StringComparer.Ordinal).ToList();
        }
        public static string Pair(string ip,string pin) {
            if(!Local(ip) || !Regex.IsMatch(pin,@"\A[0-9]{4}\z")) throw new Exception("Introdu un IP local și codul de 4 cifre.");
            var request=(HttpWebRequest)WebRequest.Create("http://"+ip+":8080/api/pair");
            request.Method="POST"; request.ContentLength=0; request.Proxy=null; request.Timeout=6000; request.ReadWriteTimeout=6000; request.KeepAlive=false;
            request.Headers[HttpRequestHeader.Authorization]="Bearer "+pin;
            try {
                using(var response=request.GetResponse()) using(var reader=new StreamReader(response.GetResponseStream(),Encoding.UTF8)) {
                    var obj=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(reader.ReadToEnd());
                    string ticket=Convert.ToString(obj["ticket"]);
                    if(!Regex.IsMatch(ticket,@"\A[0-9a-f]{32}\z")) throw new Exception("Răspuns invalid de la cameră.");
                    return "http://"+ip+":8080/#pair="+ticket;
                }
            } catch(WebException e) {
                var response=e.Response as HttpWebResponse;
                if(response!=null) {
                    int code=(int)response.StatusCode; response.Close();
                    if(code==401) throw new Exception("Cod incorect. Verifică telefonul.");
                    if(code==429) throw new Exception("Prea multe încercări. Așteaptă un minut.");
                }
                throw new Exception("Camera nu răspunde. Verifică IP-ul și serverul web.");
            }
        }
    }
    sealed class MainForm : Form {
        readonly Color bg=Color.FromArgb(16,24,36), panel=Color.FromArgb(25,37,52), accent=Color.FromArgb(114,230,206), fg=Color.FromArgb(234,242,248);
        readonly ListView list=new ListView(); readonly TextBox ip=new TextBox(), pin=new TextBox();
        readonly Label status=new Label(); readonly Button search=new Button(), connect=new Button();
        readonly System.Windows.Forms.Timer timer=new System.Windows.Forms.Timer();
        bool scanning, pairing; string signature="";
        public MainForm() {
            Text="IOS Camera Desk"; BackColor=bg; ForeColor=fg; Font=new Font("Segoe UI",10f); MinimumSize=new Size(650,440); Size=new Size(850,560);
            StartPosition=FormStartPosition.CenterScreen; AutoScaleMode=AutoScaleMode.Dpi;
            try { using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("IOS.icon")) Icon=new Icon(stream); } catch { }
            var layout=new TableLayoutPanel { Dock=DockStyle.Fill, Padding=new Padding(22), ColumnCount=1, RowCount=5 };
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize)); layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent,100)); layout.RowStyles.Add(new RowStyle(SizeType.AutoSize)); layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            var header=new FlowLayoutPanel { Dock=DockStyle.Fill, AutoSize=true, WrapContents=false, Margin=new Padding(0,0,0,18) };
            try { var picture=new PictureBox { Size=new Size(54,54), SizeMode=PictureBoxSizeMode.StretchImage, Image=Icon.ToBitmap(), Margin=new Padding(0,0,12,0) }; header.Controls.Add(picture); } catch { }
            var title=new Label { Text="IOS Camera Desk\nCamerele tale din rețeaua locală", AutoSize=true, ForeColor=fg, Font=new Font("Segoe UI",14f,FontStyle.Bold) };
            header.Controls.Add(title); layout.Controls.Add(header,0,0);
            var bar=new FlowLayoutPanel { Dock=DockStyle.Fill, AutoSize=true, Margin=new Padding(0,0,0,8) };
            StyleButton(search,"Caută camere",false); search.Click+=(s,e)=>Scan(); bar.Controls.Add(search);
            bar.Controls.Add(new Label { Text="Selectează o cameră pentru control.", AutoSize=true, ForeColor=fg, Margin=new Padding(12,9,0,0) });
            layout.Controls.Add(bar,0,1);
            list.Dock=DockStyle.Fill; list.View=View.Details; list.FullRowSelect=true; list.MultiSelect=false; list.HideSelection=false;
            list.BackColor=panel; list.ForeColor=fg; list.BorderStyle=BorderStyle.FixedSingle;
            list.Columns.Add("Cameră",270); list.Columns.Add("Adresă IP",160); list.Columns.Add("Stare",100);
            list.SelectedIndexChanged+=(s,e)=>{ if(list.SelectedItems.Count>0) { string next=(string)list.SelectedItems[0].Tag; if(ip.Text!=next) { ip.Text=next; pin.Clear(); } } };
            layout.Controls.Add(list,0,2);
            var form=new TableLayoutPanel { Dock=DockStyle.Fill, AutoSize=true, ColumnCount=3, RowCount=2, Margin=new Padding(0,14,0,6) };
            form.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,42)); form.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,26)); form.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,32));
            form.Controls.Add(new Label { Text="IP cameră", AutoSize=true },0,0); form.Controls.Add(new Label { Text="Cod de 4 cifre", AutoSize=true },1,0);
            ip.Dock=DockStyle.Fill; ip.BackColor=panel; ip.ForeColor=fg; ip.BorderStyle=BorderStyle.FixedSingle;
            pin.Dock=DockStyle.Fill; pin.BackColor=panel; pin.ForeColor=fg; pin.BorderStyle=BorderStyle.FixedSingle; pin.UseSystemPasswordChar=true; pin.MaxLength=4;
            form.Controls.Add(ip,0,1); form.Controls.Add(pin,1,1); StyleButton(connect,"Deschide controlul",true); connect.Click+=(s,e)=>Connect();
            connect.Dock=DockStyle.Fill; form.Controls.Add(connect,2,1); layout.Controls.Add(form,0,3);
            status.AutoSize=true; status.ForeColor=accent; status.Text="Pregătit."; layout.Controls.Add(status,0,4);
            Controls.Add(layout); AcceptButton=connect;
            timer.Interval=20000; timer.Tick+=(s,e)=>Scan(); Shown+=(s,e)=>{ Scan(); timer.Start(); }; FormClosed+=(s,e)=>timer.Stop();
        }
        void StyleButton(Button b,string label,bool primary) {
            b.Text=label; b.AutoSize=true; b.Padding=new Padding(9,5,9,5); b.FlatStyle=FlatStyle.Flat;
            b.FlatAppearance.BorderColor=accent; b.BackColor=primary?accent:panel; b.ForeColor=primary?bg:fg; b.Cursor=Cursors.Hand;
        }
        void Ui(Action a) { if(!IsDisposed && IsHandleCreated) try { BeginInvoke(a); } catch(InvalidOperationException) { } }
        void Scan() {
            if(scanning || pairing) return; scanning=true; search.Enabled=false; status.Text="Caut camere în rețea…";
            System.Threading.ThreadPool.QueueUserWorkItem(_=>{
                try {
                    var cameras=Network.Scan();
                    Ui(()=>{
                        string sig=String.Join("|",cameras.Select(c=>c.Ip+":"+c.Name+":"+c.Live).ToArray());
                        if(sig!=signature) {
                            string selected=ip.Text; list.BeginUpdate(); list.Items.Clear();
                            foreach(var c in cameras) {
                                var item=new ListViewItem(c.Name); item.Tag=c.Ip; item.SubItems.Add(c.Ip); item.SubItems.Add(c.Live?"LIVE":"Online"); list.Items.Add(item);
                                if(c.Ip==selected) item.Selected=true;
                            }
                            list.EndUpdate(); signature=sig;
                        }
                        status.Text=cameras.Count==0?"Nicio cameră găsită. Verifică Wi-Fi sau introdu IP-ul manual.":cameras.Count+" camere găsite. Selectează una și introdu codul.";
                        scanning=false; search.Enabled=true;
                    });
                } catch(Exception e) { Ui(()=>{ status.Text="Căutare eșuată: "+e.Message; scanning=false; search.Enabled=true; }); }
            });
        }
        void Connect() {
            if(pairing) return; string address=ip.Text.Trim(), code=pin.Text.Trim();
            if(!Network.Local(address) || !Regex.IsMatch(code,@"\A[0-9]{4}\z")) { status.Text="Introdu un IP local și codul de 4 cifre."; return; }
            pairing=true; connect.Enabled=false; status.Text="Verific codul…";
            System.Threading.ThreadPool.QueueUserWorkItem(_=>{
                try {
                    string url=Network.Pair(address,code);
                    Ui(()=>{
                        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute=true }); pin.Clear(); status.Text="Controlul a fost deschis în browser."; }
                        catch(Exception e) { status.Text="Browser indisponibil: "+e.Message; }
                        pairing=false; connect.Enabled=true;
                    });
                } catch(Exception e) { Ui(()=>{ status.Text=e.Message; pairing=false; connect.Enabled=true; }); }
            });
        }
        protected override void Dispose(bool disposing) { if(disposing) timer.Dispose(); base.Dispose(disposing); }
    }
    static class Program {
        [STAThread] static void Main() { Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false); Application.Run(new MainForm()); }
    }
}
