using System.Text;

namespace CoperaSSH.Crypto.Tests;

public class JsonTests
{
    [Fact]
    public void Round_trip_keeps_order_and_numbers_as_written()
    {
        const string Text = """{"z":1,"a":[true,false,null,-0.5e+10,"\u00e9\n\"\\"],"m":{"k":{}},"n":0,"e":[],"u":"ü/"}""";
        var value = Parse(Text);
        Assert.Equal("""{"z":1,"a":[true,false,null,-0.5e+10,"é\n\"\\"],"m":{"k":{}},"n":0,"e":[],"u":"ü/"}""", Encoded(value));
        Assert.Equal(value, JsonValue.Parse(value.Encode()));
        Assert.Equal("[1,2]", Encoded(Parse(" \n[ 1 , 2 ]\t")));
        Assert.Equal("\U0001F600", Parse("\"\\ud83d\\ude00\"").AsString());
        Assert.Equal("\"\\u0001\\u001f\"", Encoded(JsonValue.From("\u0001\u001f")));
    }

    [Theory]
    [InlineData("""{"a":1,"a":2}""")]
    [InlineData("""{"a":1,"\u0061":2}""")]
    [InlineData("[1,]")]
    [InlineData("{\"a\" 1}")]
    [InlineData("01")]
    [InlineData("1.")]
    [InlineData("-")]
    [InlineData("+1")]
    [InlineData("nul")]
    [InlineData("\"\u0001\"")]
    [InlineData("\"\\x\"")]
    [InlineData("\"\\ud800\"")]
    [InlineData("[1] 2")]
    [InlineData("// c\n1")]
    [InlineData("")]
    [InlineData("{")]
    [InlineData("\"abc")]
    [InlineData("\uFEFF{}")]
    public void Invalid_json_is_refused(string text) => Fixed.Fails("invalid-input", () => Parse(text));

    [Fact]
    public void Invalid_utf8_and_deep_nesting_are_refused()
    {
        Fixed.Fails("invalid-input", () => JsonValue.Parse([0x22, 0xC3, 0x28, 0x22]));
        Parse(new string('[', 64) + new string(']', 64));
        Fixed.Fails("invalid-input", () => Parse(new string('[', 65) + new string(']', 65)));
        Fixed.Fails("invalid-input", () => Parse(new string('[', 64) + "1" + new string(']', 64)));
    }

    [Fact]
    public void Integers_are_strict()
    {
        Assert.Equal(22, Parse("22").AsInteger());
        Assert.Equal(-22, Parse("-22").AsInteger());
        Assert.All(["22.0", "2e1", "99999999999999999999", "\"22\""], text => Assert.Null(Parse(text).AsInteger()));
    }

    [Fact]
    public void Edits_keep_every_other_field_in_place()
    {
        var item = Fixed.Plaintext("""{"kind":"host","address":"a","port":2222,"label":null,"x-new":{"deep":[1,2.50]},"tags":["a"]}""");
        Assert.Null(item.Json.Present("label"));
        var edited = item.Json.With("username", JsonValue.From("root")).With("port", null).With("label", JsonValue.From("Web")).With("absent", null);
        Assert.Equal("""{"kind":"host","address":"a","label":"Web","x-new":{"deep":[1,2.50]},"tags":["a"],"username":"root"}""", Encoded(edited));
        Assert.Equal(2222, item.Json["port"]!.AsInteger());
    }

    [Theory]
    [InlineData("[]")]
    [InlineData("""{"name":"x"}""")]
    [InlineData("""{"kind":3}""")]
    [InlineData("""{"kind":null}""")]
    public void Items_need_a_string_kind(string text) => Fixed.Fails("invalid-input", () => Fixed.Plaintext(text));

    [Fact]
    public void An_item_opens_only_in_its_vault_under_its_id_and_version()
    {
        using var key = Fixed.Vault();
        var cipher = new ItemCipher(Fixed.VaultId, key);
        var item = Fixed.Plaintext("""{"kind":"snippet","body":"x","n":1.50}""");
        var sealedItem = cipher.Seal(item, Fixed.Item);
        Assert.Equal(item, cipher.Open(sealedItem));
        Fixed.Fails("authentication", () => new ItemCipher(Fixed.OtherVaultId, key).Open(sealedItem));
        Fixed.Fails("authentication", () => cipher.Open(sealedItem with { Id = Fixed.OtherItem }));
        Fixed.Fails("invalid-input", () => cipher.Open(sealedItem with { KeyVersion = 2 }));
    }

    private static JsonValue Parse(string text) => JsonValue.Parse(Encoding.UTF8.GetBytes(text));

    private static string Encoded(JsonValue value) => Encoding.UTF8.GetString(value.Encode());
}
